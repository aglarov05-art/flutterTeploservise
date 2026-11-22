import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:dio/dio.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/api_models.dart';
import '../models/user_role.dart';
import '../models/permission_key.dart';
import '../providers/auth_providers.dart';
import '../providers/user_presence_provider.dart';
import '../providers/theme_provider.dart';
import '../providers/map_tile_provider.dart';
import '../services/auth_service.dart';
import '../services/boiler_house_service.dart';
import '../services/location_service.dart';
import '../services/incident_service.dart';
import '../services/user_service.dart';
import '../services/avatar_cache_service.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../repositories/sync_repository.dart';
import '../utils/app_theme.dart';
import '../utils/time_formatter.dart';
import '../widgets/user_avatar_widget.dart';
import '../widgets/create_user_sheet.dart';
import '../widgets/websocket_diagnostics_sheet.dart';
import 'accounts_mass_screen.dart';
import 'action_log_list_screen.dart';
import 'permission_editor_screen.dart';
import 'profile_screen.dart';
import 'payment_documents_screen.dart';
import 'data_import_screen.dart';
import 'import_xls_screen.dart';
import 'activity_monitor_screen.dart';
import 'gis_screen.dart';
import 'org_requisites_screen.dart';
import 'organizations_screen.dart';
import 'residents_management_screen.dart';
import 'tariffs_screen.dart';
import 'extra_services_screen.dart';
import 'billing_screen.dart';
import 'reports_screen.dart';
import 'benefits_screen.dart';
import 'meter_readings_screen.dart';
import 'debt_notices_screen.dart';
import 'subsidies_screen.dart';
import 'receipt_generation_screen.dart';
import 'archives_screen.dart';
import 'custom_report_screen.dart';
import 'audit_finance_screen.dart';
import 'address_book_screen.dart';
import 'management_company_list_screen.dart';
import '../widgets/logout_confirm.dart';
import '../providers/pending_count_provider.dart';
import 'sync_queue_screen.dart';
import '../widgets/offline_guard.dart';
import 'settings/settings_catalog.dart';
import 'settings/settings_ios_widgets.dart';
import 'settings/settings_category_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  APIUserResponse? _currentUser;
  bool _isLoading = true;
  final ValueNotifier<bool> _showPipesNotifier = ValueNotifier<bool>(true);

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String _searchQuery = '';
  bool _isSearchFocused = false;

  /// Активная категория в двухколоночном режиме на широких экранах (macOS/iPad).
  String? _selectedCategoryId;
  String? _highlightedEntryId;

  @override
  void initState() {
    super.initState();
    _loadCurrentUser();
    _searchFocusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (mounted) {
      setState(() => _isSearchFocused = _searchFocusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    _searchFocusNode.removeListener(_onFocusChange);
    _searchFocusNode.dispose();
    _searchController.dispose();
    _showPipesNotifier.dispose();
    super.dispose();
  }

  Future<void> _loadCurrentUser() async {
    try {
      final authService = ref.read(authServiceProvider);
      final user = await authService.getCurrentUser();
      if (mounted) {
        setState(() {
          _currentUser = user;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _confirmDeleteAllDocs(BuildContext hostContext) async {
    final confirmed = await showDialog<bool>(
      context: hostContext,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Row(children: [
          const Icon(Icons.warning_amber, color: Colors.red, size: 28),
          const SizedBox(width: 8),
          Text('Удалить ВСЕ документы?',
              style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface, fontSize: 18)),
        ]),
        content: Text(
          'Будут удалены ВСЕ платёжные документы и кассирские операции. '
          'Это действие необратимо!\n\n'
          'После удаления загрузите данные заново через Импорт XLS.',
          style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface.withAlpha(180)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('УДАЛИТЬ ВСЁ',
                style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true || !hostContext.mounted) return;

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.delete('/payment-documents/delete-all',
          queryParameters: {'confirm': 'YES'});
      final data = resp.data as Map<String, dynamic>? ?? {};
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
          content: Text(
              '🗑️ Удалено: ${data['deleted_documents'] ?? 0} документов, ${data['deleted_operations'] ?? 0} операций'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
          content: Text('❌ Ошибка: $e'),
          backgroundColor: Colors.red,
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
          backgroundColor: Colors.red,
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
      ScaffoldMessenger.of(hostContext).showSnackBar(const SnackBar(
        content: Text('✅ Все периоды оплаты соответствуют зачёту — править нечего'),
        backgroundColor: Colors.green,
      ));
      return;
    }

    // ── Шаг 2: показываем КАЖДУЮ правку и просим подтверждение ──
    final confirmed = await showDialog<bool>(
      context: hostContext,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Row(children: [
          const Icon(Icons.rule, color: Colors.amber, size: 26),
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
                style: const TextStyle(
                    color: Colors.amber, fontWeight: FontWeight.bold)),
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
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 5),
      ));
    } catch (e) {
      if (hostContext.mounted) Navigator.pop(hostContext);
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
          content: Text('❌ Ошибка: ${_dioMessage(e)}'),
          backgroundColor: Colors.red,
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
    showDialog(
      context: hostContext,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        content: Row(
          children: [
            const CircularProgressIndicator(color: AppTheme.primaryBlue),
            const SizedBox(width: 24),
            Expanded(
              child: Text(
                'Загрузка данных с сервера...',
                style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface),
              ),
            ),
          ],
        ),
      ),
    );

    try {
      final syncRepo = ref.read(syncRepositoryProvider);
      final bhService = ref.read(boilerHouseServiceProvider);
      final locService = ref.read(locationServiceProvider);
      final incService = ref.read(incidentServiceProvider);

      await syncRepo.clearAllCachedData();
      await Future.wait([
        bhService.getAllBoilerHouses(),
        locService.getAllSavedLocations(),
        incService.getAllIncidents(),
      ]);

      if (hostContext.mounted) {
        Navigator.pop(hostContext);
        ScaffoldMessenger.of(hostContext).showSnackBar(
          const SnackBar(
            content: Text('✅ Все данные загружены с сервера'),
            backgroundColor: AppTheme.successGreen,
          ),
        );
      }
    } catch (e) {
      if (hostContext.mounted) {
        Navigator.pop(hostContext);
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(
            content: Text('❌ Ошибка: $e'),
            backgroundColor: AppTheme.errorRed,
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
    final perms = r.watch(permissionStateProvider);
    final counts = r.watch(pendingCountsProvider).value ?? const PendingCounts();
    final currentTheme = r.watch(themeControllerProvider);

    final canAccountCreate = perms.hasPermission(PermissionKey.accountCreate);
    final canAccountUpdate = perms.hasPermission(PermissionKey.accountUpdate);
    final canDataExport = perms.hasPermission(PermissionKey.dataExport);
    final canDataImport = perms.hasPermission(PermissionKey.dataImport);
    final canUserRead = perms.hasPermission(PermissionKey.userRead);
    final canResidentRead = perms.hasPermission(PermissionKey.residentRead);
    final canLocationRead = perms.hasPermission(PermissionKey.savedLocationRead);
    final canMcRead = perms.hasPermission(PermissionKey.managementCompanyRead);
    final isSuperadmin = TenantService.isSuperadmin;
    final isAdmin = perms.isAdmin;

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
                subtitle: 'Массовое начисление по тарифам за выбранный период',
                icon: Icons.calculate_outlined,
                iconColor: Colors.purple,
                keywords: const [
                  'начислить', 'расчет', 'биллинг', 'месяц', 'период', 'массовое',
                ],
                onTap: () => _pushScreen(hostContext, const BillingScreen()),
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
                id: 'activity_monitor',
                title: 'Монитор активности',
                subtitle: 'Кто платит стабильно, а кто злостный неплательщик',
                icon: Icons.monitor_heart_outlined,
                iconColor: Colors.redAccent,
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
          SettingsSubgroup(
            title: 'Загрузка из таблиц',
            entries: [
              SettingsEntry(
                id: 'import_xls',
                title: 'Импорт XLS',
                subtitle: 'Загрузка лицевых счетов и платёжных документов из Excel',
                icon: Icons.file_upload_outlined,
                iconColor: Colors.teal,
                keywords: const [
                  'xls', 'xlsx', 'excel', 'эксель', 'таблица', 'импорт', 'загрузить файл',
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
                    iconColor: AppTheme.errorRed,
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
          if (canAccountCreate)
            SettingsSubgroup(
              title: 'Лицевые счета',
              footer: 'Дома, где счета уже созданы, снимаются автоматически.',
              entries: [
                SettingsEntry(
                  id: 'accounts_mass',
                  title: 'Лицевые счета по квартирам',
                  subtitle: 'Массовое создание сразу по домам котельных или из таблицы',
                  icon: Icons.playlist_add_rounded,
                  iconColor: Colors.indigo,
                  keywords: const [
                    'лицевые счета', 'л/с', 'квартиры', 'массовое создание', 'абоненты',
                  ],
                  onTap: () => _pushScreen(hostContext, const AccountsMassScreen()),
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
              SettingsEntry(
                id: 'meter_readings',
                title: 'Показания счётчиков',
                subtitle: 'Ввод показаний газа, электричества и воды',
                icon: Icons.speed_rounded,
                iconColor: Colors.orange,
                keywords: const [
                  'счетчики', 'показания', 'ипу', 'приборы учета', 'вода', 'газ', 'свет', 'электричество',
                ],
                onTap: () => _pushScreen(hostContext, const MeterReadingsScreen()),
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
                iconColor: Colors.red,
                keywords: const [
                  'уведомления', 'претензии', 'долги', 'должники', 'суд', 'досудебное', 'письма',
                ],
                onTap: () => _pushScreen(hostContext, const DebtNoticesScreen()),
              ),
            ],
          ),
        ],
      ),

      SettingsCategory(
        id: 'analytics',
        title: 'Отчёты и аналитика',
        shortSummary: 'Ведомости, реестры, конструктор отчётов',
        introDescription:
            'Готовые финансовые реестры, старение долгов, честная собираемость '
            'и гибкий конструктор отчётов с экспортом в PDF и CSV.',
        icon: Icons.assessment_rounded,
        color: const Color(0xFF0A84FF),
        secondaryColor: const Color(0xFF0055CC),
        groupIndex: 0,
        subgroups: [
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
        ],
      ),

      // ── Группа 1: Обмен данными, люди и справочники ────────────────────
      if (canDataExport || canDataImport)
        SettingsCategory(
          id: 'gis_exchange',
          title: 'ГИС ЖКХ и обмен данными',
          shortSummary: 'Шаблоны портала, импорт JSON и ZIP',
          introDescription:
              'Выгрузка и загрузка официальных шаблонов портала ГИС ЖКХ '
              'и резервный импорт данных по котельным и домам.',
          icon: Icons.account_balance_rounded,
          color: const Color(0xFF00B4A6),
          secondaryColor: const Color(0xFF00837A),
          groupIndex: 1,
          subgroups: [
            SettingsSubgroup(
              title: 'Портал и импорт',
              footer: 'Официальные шаблоны ГИС ЖКХ и импорт данных из выгрузок.',
              entries: [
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
                    title: 'Импорт данных',
                    subtitle: 'Загрузка котельных, домов и архивов (JSON, ZIP)',
                    icon: Icons.cloud_upload_outlined,
                    iconColor: const Color(0xFF00A8CC),
                    keywords: const [
                      'импорт', 'загрузка', 'json', 'zip', 'архив', 'котельные', 'дома', 'перенос',
                    ],
                    onTap: () => _pushScreen(
                      hostContext,
                      const OfflineGuard(
                        feature: 'Импорт данных',
                        child: DataImportScreen(),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),

      if (canUserRead || canResidentRead || canLocationRead || canMcRead || isSuperadmin)
        SettingsCategory(
          id: 'people_orgs',
          title: 'Люди и справочники',
          shortSummary: 'Сотрудники, жильцы, адреса, УК',
          introDescription:
              'Управление сотрудниками и правами доступа, базой жильцов, '
              'справочником адресов и управляющими компаниями.',
          icon: Icons.people_alt_rounded,
          color: const Color(0xFF32ADE6),
          secondaryColor: const Color(0xFF0077B6),
          groupIndex: 1,
          subgroups: [
            if (canUserRead || canResidentRead)
              SettingsSubgroup(
                title: 'Пользователи и жильцы',
                footer: 'Управление учётными записями сотрудников и жильцами домов.',
                entries: [
                  if (canUserRead)
                    SettingsEntry(
                      id: 'users_management',
                      title: 'Управление пользователями',
                      subtitle: 'Сотрудники, роли, права доступа, пароли и GPS',
                      icon: Icons.people_outline_rounded,
                      iconColor: AppTheme.primaryBlue,
                      keywords: const [
                        'пользователи', 'сотрудники', 'роли', 'права', 'пароль', 'блокировка', 'gps', 'доступ',
                      ],
                      onTap: () => _pushScreen(hostContext, const UserManagementScreen()),
                    ),
                  if (canResidentRead)
                    SettingsEntry(
                      id: 'residents_management',
                      title: 'Управление жильцами',
                      subtitle: 'Добавление, редактирование и блокировка жильцов',
                      icon: Icons.groups_rounded,
                      iconColor: Colors.amber.shade700,
                      keywords: const [
                        'жильцы', 'собственники', 'квартиранты', 'абоненты', 'личный кабинет',
                      ],
                      onTap: () => _pushScreen(hostContext, const ResidentsManagementScreen()),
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
                      subtitle: 'Дома без привязки к котельной',
                      icon: Icons.home_work_outlined,
                      iconColor: Colors.cyan,
                      keywords: const [
                        'адреса', 'дома', 'улицы', 'справочник', 'база', 'мкд',
                      ],
                      onTap: () => _pushScreen(hostContext, const AddressBookScreen()),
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
                    iconColor: AppTheme.successGreen,
                    keywords: const [
                      'организации', 'тенант', 'суперадмин', 'компании', 'подключение',
                    ],
                    onTap: () => _pushScreen(hostContext, const OrganizationsScreen()),
                  ),
                ],
              ),
          ],
        ),

      // ── Группа 2: Приложение, карта и синхронизация ────────────────────
      SettingsCategory(
        id: 'appearance',
        title: 'Оформление и карта',
        shortSummary: 'Тема, подложка карты, теплотрассы',
        introDescription:
            'Настройте светлую или тёмную тему приложения, стиль подложки '
            'карты и отображение теплотрасс.',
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
              SettingsEntry(
                id: 'show_pipes',
                title: 'Показать трубы',
                subtitle: 'Отображение теплотрасс на карте',
                icon: Icons.route_rounded,
                iconColor: Colors.teal,
                keywords: const [
                  'трубы', 'теплотрассы', 'сети', 'слои', 'карта',
                ],
                customBuilder: (ctx) => ValueListenableBuilder<bool>(
                  valueListenable: _showPipesNotifier,
                  builder: (bCtx, showPipes, _) => _buildToggleRow(
                    bCtx,
                    icon: Icons.route_rounded,
                    iconColor: Colors.teal,
                    title: 'Показать трубы',
                    subtitle: 'Отображение теплотрасс на карте',
                    value: showPipes,
                    onChanged: (v) => _showPipesNotifier.value = v,
                  ),
                ),
              ),
              SettingsEntry(
                id: 'map_tile',
                title: 'Подложка карты',
                subtitle: 'Выберите стиль карты (схема, спутник, тёмная и др.)',
                icon: Icons.map_rounded,
                iconColor: AppTheme.primaryBlue,
                keywords: const [
                  'карта', 'подложка', 'спутник', 'тайлы', 'стиль карты', '2gis', 'osm',
                ],
                customBuilder: (ctx) => _buildMapTileSelector(ctx, r),
              ),
            ],
          ),
          SettingsSubgroup(
            title: 'Интерфейс и журнал',
            entries: [
              SettingsEntry(
                id: 'buttons_setup',
                title: 'Настройка кнопок и меню',
                subtitle: 'Выберите быстрые действия и порядок элементов',
                icon: Icons.tune_rounded,
                iconColor: Colors.purpleAccent,
                keywords: const ['кнопки', 'меню', 'быстрые действия', 'панель'],
                onTap: () {
                  ScaffoldMessenger.of(hostContext).showSnackBar(
                    const SnackBar(content: Text('Настройка кнопок скоро появится')),
                  );
                },
              ),
              SettingsEntry(
                id: 'tracking_setup',
                title: 'Настройка отслеживаний действий',
                subtitle: 'Управляйте типами событий журнала',
                icon: Icons.power_settings_new_rounded,
                iconColor: AppTheme.primaryBlue,
                keywords: const ['отслеживание', 'журнал', 'события', 'логи'],
                onTap: () {
                  ScaffoldMessenger.of(hostContext).showSnackBar(
                    const SnackBar(content: Text('Настройка отслеживаний скоро появится')),
                  );
                },
              ),
            ],
          ),
        ],
      ),

      SettingsCategory(
        id: 'sync_network',
        title: 'Синхронизация и сеть',
        shortSummary: counts.isEmpty
            ? 'Всё синхронизировано, WebSocket'
            : 'Не отправлено: ${counts.unsynced}'
                '${counts.problems > 0 ? ' · ошибок: ${counts.problems}' : ''}',
        introDescription:
            'Управление офлайн-очередью, полная перезагрузка кэша с сервера '
            'и диагностика реального времени.',
        icon: Icons.cloud_sync_rounded,
        color: counts.problems > 0 ? AppTheme.errorRed : const Color(0xFF64748B),
        secondaryColor:
            counts.problems > 0 ? const Color(0xFFC81E1E) : const Color(0xFF475569),
        groupIndex: 2,
        badgeCount: counts.problems > 0 ? counts.problems : counts.unsynced,
        badgeIsError: counts.problems > 0,
        subgroups: [
          SettingsSubgroup(
            title: 'Данные и офлайн',
            footer: 'Полная пересинхронизация заново скачивает котельные, дома и инциденты.',
            entries: [
              SettingsEntry(
                id: 'sync_queue',
                title: 'Очередь синхронизации',
                subtitle: counts.isEmpty
                    ? 'Всё отправлено · данные для работы без сети'
                    : 'Не отправлено: ${pluralChanges(counts.unsynced)}'
                        '${counts.problems > 0 ? ' · ошибок: ${counts.problems}' : ''}',
                icon: counts.problems > 0
                    ? Icons.sync_problem_rounded
                    : Icons.cloud_sync_outlined,
                iconColor:
                    counts.problems > 0 ? AppTheme.errorRed : Colors.blueAccent,
                badgeCount: counts.problems > 0 ? counts.problems : counts.unsynced,
                badgeIsError: counts.problems > 0,
                keywords: const [
                  'синхронизация', 'очередь', 'офлайн', 'без сети', 'не отправлено', 'кэш',
                ],
                onTap: () => _pushScreen(hostContext, const SyncQueueScreen()),
              ),
              SettingsEntry(
                id: 'full_sync',
                title: 'Загрузить все данные с сервера',
                subtitle: 'Очистить локальный кэш и скачать свежие данные',
                icon: Icons.cloud_download_outlined,
                iconColor: Colors.orangeAccent,
                showChevron: false,
                keywords: const [
                  'загрузить', 'обновить', 'кэш', 'пересинхронизация', 'сервер', 'сбросить кэш',
                ],
                onTap: () => _handleFullSync(hostContext),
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
    ];

    return categories.where((c) => c.isNotEmpty).toList();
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

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: _isLoading
            ? const Center(
                child: CircularProgressIndicator(color: AppTheme.primaryBlue),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final isSplitView = constraints.maxWidth >= 860;
                  if (isSplitView) {
                    return _buildSplitLayout(
                      context,
                      categories: categories,
                      isDark: isDark,
                      onSurface: onSurface,
                    );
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

  Widget _buildMobileLayout(
    BuildContext context, {
    required List<SettingsCategory> categories,
    required bool isDark,
    required Color onSurface,
  }) {
    final isSearching = _isSearchFocused || _searchQuery.isNotEmpty;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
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
                child: _searchQuery.trim().isNotEmpty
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
              : SettingsCategoryBody(
                  key: ValueKey(activeCategory.id),
                  category: activeCategory,
                  highlightedEntryId: _highlightedEntryId,
                  padding: const EdgeInsets.fromLTRB(28, 20, 28, 40),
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
    final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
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
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
      children: [
        if (showQuickChips) ...[
          _buildQuickSearchChips(context, categories),
          const SizedBox(height: 16),
        ],

        // ── Карточка профиля (Apple Account-style) ──
        if (_currentUser != null) ...[
          _buildProfileHeroCard(context, _currentUser!),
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
                  title: cat.title,
                  subtitle: cat.shortSummary,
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
                      color: Theme.of(context).brightness == Brightness.dark
                          ? AppTheme.errorRed
                          : AppTheme.errorRedLight,
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Выйти из аккаунта',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(context).brightness == Brightness.dark
                              ? AppTheme.errorRed
                              : AppTheme.errorRedLight,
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
    final accent = isDark ? AppTheme.primaryBlue : AppTheme.primaryBlueLight;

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
    final color = isError ? AppTheme.errorRed : AppTheme.primaryBlue;

    return SettingsGlassGroup(
      dividerIndent: 16,
      children: [
        SettingsNavTile(
          icon: isError ? Icons.sync_problem_rounded : Icons.cloud_sync_rounded,
          iconColor: color,
          title: isError ? 'Есть ошибки синхронизации' : 'Ожидают отправки',
          subtitle: 'Не отправлено: ${pluralChanges(counts.unsynced)}'
              '${isError ? ' · ошибок: ${counts.problems}' : ''}',
          badgeCount: isError ? counts.problems : counts.unsynced,
          badgeIsError: isError,
          onTap: () => _pushScreen(context, const SyncQueueScreen()),
        ),
      ],
    );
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
    final matchesProfile = _currentUser != null &&
        ('профиль аккаунт аватар фото логин пароль личные данные'.contains(normQ) ||
            normalizeSettingsQuery(_fullUserName(_currentUser!)).contains(normQ));
    final matchesLogout = 'выйти выход разлогиниться смена аккаунта'.contains(normQ);

    final totalFound =
        matches.length + (matchesProfile ? 1 : 0) + (matchesLogout ? 1 : 0);

    if (totalFound == 0) {
      final onSurface = Theme.of(context).colorScheme.onSurface;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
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
        iconColor: AppTheme.successGreen,
        title: 'Профиль',
        breadcrumb: 'Аккаунт',
        subtitle: '${_fullUserName(_currentUser!)} · ${_currentUser!.role.title}',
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
        iconColor: AppTheme.errorRed,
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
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
                    style: TextStyle(
                      color: isDestructive
                          ? (isDark ? AppTheme.errorRed : AppTheme.errorRedLight)
                          : onSurface,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    breadcrumb,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: (isDark ? AppTheme.primaryBlue : AppTheme.primaryBlueLight)
                          .withAlpha(220),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    HighlightedText(
                      text: subtitle,
                      query: _searchQuery,
                      maxLines: 2,
                      style: TextStyle(
                        color: onSurface.withAlpha(135),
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
            activeThumbColor: AppTheme.successGreen,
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
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withAlpha(14)
                  : Colors.black.withAlpha(14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                _buildThemeButton(ctx, r, 'Система', ThemePreference.system, currentTheme),
                _buildThemeButton(ctx, r, 'Светлая', ThemePreference.light, currentTheme),
                _buildThemeButton(ctx, r, 'Тёмная', ThemePreference.dark, currentTheme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThemeButton(
    BuildContext ctx,
    WidgetRef r,
    String label,
    ThemePreference pref,
    ThemePreference currentTheme,
  ) {
    final isSelected = currentTheme == pref;
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    final onSurface = Theme.of(ctx).colorScheme.onSurface;

    return Expanded(
      child: GestureDetector(
        onTap: () => r.read(themeControllerProvider.notifier).setTheme(pref),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark ? const Color(0xFF3A3A3C) : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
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
              const SettingsSquircleIcon(
                icon: Icons.map_rounded,
                color: AppTheme.primaryBlue,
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
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: mapTileDisplayOptions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (itemCtx, index) {
                final option = mapTileDisplayOptions[index];
                return _buildTileOption(itemCtx, r, option, currentSource);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTileOption(
    BuildContext ctx,
    WidgetRef r,
    MapTileDisplayInfo option,
    MapTileSource currentSource,
  ) {
    final isSelected = currentSource == option.source;
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    final onSurface = Theme.of(ctx).colorScheme.onSurface;
    final accent = isDark ? AppTheme.primaryBlue : AppTheme.primaryBlueLight;

    return GestureDetector(
      onTap: () => r.read(mapTileSourceProvider.notifier).setSource(option.source),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 102,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? accent.withAlpha(isDark ? 36 : 22)
              : (isDark ? Colors.white.withAlpha(10) : Colors.black.withAlpha(8)),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isSelected
                ? accent
                : (isDark ? Colors.white.withAlpha(18) : Colors.black.withAlpha(14)),
            width: isSelected ? 1.8 : 0.8,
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
  bool _showUsersOnMap = true;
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
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios, color: Theme.of(context).colorScheme.onSurface, size: 20),
          tooltip: 'Назад',
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Пользователи',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600, fontSize: 17)),
        centerTitle: true,
        actions: [
          // Создавать пользователей — только с правом user.create.
          // Кнопка была видна всем, кто попал на экран (user.read), и
          // заполненная форма упиралась в 403 на отправке.
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.userCreate))
            IconButton(
              icon: const Icon(Icons.person_add_alt_1_outlined, color: AppTheme.primaryBlue, size: 24),
              tooltip: 'Создать пользователя',
              onPressed: () => _showCreateUserDialog(context),
            ),
        ],
      ),
      body: usersState.isLoading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.primaryBlue))
          : usersState.error != null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 48),
                      const SizedBox(height: 16),
                      Text(usersState.error!, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180), fontSize: 16)),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: () {
                          ref.read(usersWithPresenceProvider.notifier).refresh();
                        },
                        child: const Text('Повторить'),
                      ),
                    ],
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
      color: AppTheme.primaryBlue,
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          const SizedBox(height: 8),
          // Search bar
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(10),
            ),
            child: TextField(
              controller: _searchController,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16),
              decoration: InputDecoration(
                hintText: 'Поиск пользователей...',
                hintStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(97)),
                prefixIcon: Icon(Icons.search, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.clear, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 18),
                        onPressed: () => _searchController.clear(),
                      )
                    : null,
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Show on map toggle
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(14),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text('Показывать пользователей на карте',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15)),
                ),
                Switch.adaptive(
                  value: _showUsersOnMap,
                  onChanged: (v) => setState(() => _showUsersOnMap = v),
                  activeThumbColor: AppTheme.successGreen,
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),

          // Active users
          if (activeUsers.isNotEmpty) ...[
            _buildUserSectionHeader('Активные'),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (int i = 0; i < activeUsers.length; i++) ...[
                    _buildUserTile(activeUsers[i], usersState),
                    if (i < activeUsers.length - 1)
                      Divider(
                        height: 1,
                        color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
                        indent: 72,
                        endIndent: 16,
                      ),
                  ],
                ],
              ),
            ),
          ],

          // Deactivated users (can be re-activated via toggle)
          if (deactivatedUsers.isNotEmpty) ...[
            const SizedBox(height: 20),
            _buildUserSectionHeader('Деактивированные'),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (int i = 0; i < deactivatedUsers.length; i++) ...[
                    _buildUserTile(deactivatedUsers[i], usersState, isDeactivated: true),
                    if (i < deactivatedUsers.length - 1)
                      Divider(
                        height: 1,
                        color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
                        indent: 72,
                        endIndent: 16,
                      ),
                  ],
                ],
              ),
            ),
          ],

          // Blocked users (toggle disabled — must unblock first)
          if (blockedUsers.isNotEmpty) ...[
            const SizedBox(height: 20),
            _buildUserSectionHeader('Заблокированные'),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (int i = 0; i < blockedUsers.length; i++) ...[
                    _buildUserTile(blockedUsers[i], usersState, isBlocked: true),
                    if (i < blockedUsers.length - 1)
                      Divider(
                        height: 1,
                        color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
                        indent: 72,
                        endIndent: 16,
                      ),
                  ],
                ],
              ),
            ),
          ],

          const SizedBox(height: 40),
        ],
      ),
    );
  }

  Widget _buildUserSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
          fontSize: 13,
          fontWeight: FontWeight.w500,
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
    subtitleParts.add(user.username); // Добавляем логин (username) всегда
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
                        color: AppTheme.successGreen,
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
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: isBlocked
                              ? AppTheme.errorRed.withAlpha(30)
                              : isDeactivated
                                  ? AppTheme.warningOrange.withAlpha(30)
                                  : AppTheme.successGreen.withAlpha(30),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          isBlocked ? 'Заблокирован' : isDeactivated ? 'Деактивирован' : 'Активен',
                          style: TextStyle(
                            color: isBlocked ? AppTheme.errorRed : isDeactivated ? AppTheme.warningOrange : AppTheme.successGreen,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (subtitleParts.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      '$role • ${subtitleParts.join(' • ')}',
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
                        color: isOnline ? AppTheme.successGreen : Theme.of(context).colorScheme.onSurface.withAlpha(97),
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
                // Allow re-activation of deactivated users
                // Prevent self-deactivation
                final authService = ref.read(authServiceProvider);
                try {
                  final me = await authService.getCurrentUser();
                  if (me.id == user.id) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Невозможно деактивировать самого себя'),
                          backgroundColor: AppTheme.errorRed,
                        ),
                      );
                    }
                    return;
                  }
                } catch (_) {}

                // Проверка выше делает сетевой запрос — экран мог закрыться.
                if (!mounted) return;

                if (!newValue) {
                  // Confirm deactivation
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      title: Text('Деактивация', style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                      content: Text(
                        'Деактивировать пользователя ${_getFullName(user)}?\n\nПользователь будет отключён от системы и не сможет войти.',
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180)),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Отмена'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Деактивировать',
                              style: TextStyle(color: AppTheme.errorRed)),
                        ),
                      ],
                    ),
                  );
                  if (confirmed != true) return;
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
                      backgroundColor: success ? AppTheme.successGreen : AppTheme.errorRed,
                    ),
                  );
                }
              },
              activeThumbColor: AppTheme.primaryBlue,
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
          backgroundColor: AppTheme.successGreen,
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

  String _getFullName() {
    final parts = [user.lastName, user.firstName, user.middleName]
        .where((s) => s != null && s.trim().isNotEmpty)
        .map((s) => s!.trim())
        .toList();
    if (parts.isNotEmpty) return parts.join(' ');
    if (user.fullName?.trim().isNotEmpty == true) return user.fullName!.trim();
    return user.username;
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
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 80,
    );
    if (picked == null) return;

    try {
      final dio = ref.read(dioProvider);
      final userService = UserService(dio);
      await userService.uploadAvatar(user.id, File(picked.path));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Аватар обновлён')),
        );
        // Refresh users list
        ref.invalidate(usersProvider);
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка загрузки: $e')),
        );
      }
    }
  }

  void _showFullscreenAvatar(BuildContext context) {
    if (user.avatarUrl == null || user.avatarUrl!.isEmpty) return;
    final fullUrl = AvatarCacheService.buildAvatarUrl(user.avatarUrl!);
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
                    tag: 'admin_avatar_${user.id}',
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
    final usersState = ref.watch(usersWithPresenceProvider);
    final isOnline = usersState.isUserOnline(user.id);
    final lastSeen = usersState.lastSeenFor(user.id);
    final hasLocation = usersState.hasLocationFor(user.id);
    final lat = usersState.lastLatFor(user.id) ?? 0;
    final lng = usersState.lastLngFor(user.id) ?? 0;

    // Определяем текст «Последний вход»
    final lastSeenText = TimeFormatter.formatActivitySummary(
      isOnline: isOnline,
      lastLoginAt: lastSeen,
    );

    final perms = ref.watch(permissionStateProvider);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios, color: Theme.of(context).colorScheme.onSurface, size: 20),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Профиль',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600)),
        centerTitle: true,
        actions: [
          PopupMenuButton<String>(
            icon: Icon(Icons.more_horiz, color: Theme.of(context).colorScheme.onSurface.withAlpha(180), size: 24),
            onSelected: (value) {
              if (value == 'activity') {
                _showUserAccountActivity(context, ref);
              } else if (value == 'ping_gps') {
                _pingUserLocation(context, ref);
              } else if (value == 'refresh_gps') {
                _refreshLatestLocation(context, ref);
              }
            },
            itemBuilder: (_) => [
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
                const PopupMenuItem(
                  value: 'refresh_gps',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.gps_fixed, color: Colors.blue),
                    title: Text('Обновить координаты'),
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
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            const SizedBox(height: 16),

            // Avatar with camera button
            Stack(
              children: [
                GestureDetector(
                  onTap: () => _showFullscreenAvatar(context),
                  child: Hero(
                    tag: 'admin_avatar_${user.id}',
                    child: UserAvatarWidget(
                      avatarUrl: user.avatarUrl,
                      displayName: _getFullName(),
                      userId: user.id,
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
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryBlue,
                        shape: BoxShape.circle,
                        border: Border.all(color: Theme.of(context).scaffoldBackgroundColor, width: 2),
                      ),
                      child: const Icon(Icons.camera_alt, color: Colors.white, size: 14),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Name
            Text(
              _getFullName(),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),

            // Position
            if (user.position?.isNotEmpty == true)
              Text(
                user.position!,
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 15),
              ),
            const SizedBox(height: 8),

            // Online status indicator
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: isOnline
                    ? AppTheme.successGreen.withAlpha(30)
                    : user.isActive
                        ? Theme.of(context).colorScheme.onSurface.withAlpha(15)
                        : AppTheme.errorRed.withAlpha(30),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                isOnline ? '● Онлайн' : (user.isActive ? 'Оффлайн' : 'Заблокирован'),
                style: TextStyle(
                  color: isOnline ? AppTheme.successGreen : (user.isActive ? Theme.of(context).colorScheme.onSurface.withAlpha(140) : AppTheme.errorRed),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),

            const SizedBox(height: 24),

            // Действия над пользователем — каждое по своему праву.
            //
            // Раньше весь блок показывался любому, у кого есть user.read:
            // человек видел «Редакт.», «Пароль», «Права доступа», нажимал —
            // и получал 403 без объяснения. Теперь кнопки, которых сервер не
            // разрешит, не рисуются вовсе.
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (perms.hasPermission(PermissionKey.userUpdate))
                  _buildActionButton(context, Icons.edit, 'Редакт.', AppTheme.successGreen, () {
                    _showEditUserDialog(context, ref, user);
                  }),
                _buildActionButton(
                  context,
                  Icons.map_outlined,
                  'На карте',
                  hasLocation ? AppTheme.primaryBlue : Theme.of(context).colorScheme.onSurface.withAlpha(60),
                  hasLocation
                      ? () => _open2GIS(context, lat, lng)
                      : () {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Местоположение пока неизвестно')),
                          );
                        },
                ),
                if (perms.hasPermission(PermissionKey.userUpdate))
                  _buildActionButton(context, Icons.vpn_key, 'Пароль', AppTheme.warningOrange, () {
                    _showChangePasswordDialog(context, ref, user);
                  }),
                if (perms.hasPermission(PermissionKey.actionLogRead))
                  _buildActionButton(context, Icons.article_outlined, 'Журнал', Colors.purpleAccent, () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ActionLogListScreen(initialUserId: user.id),
                      ),
                    );
                  }),
              ],
            ),

            if (perms.hasPermission(PermissionKey.userUpdate) ||
                perms.hasPermission(PermissionKey.userManagePermissions)) ...[
              const SizedBox(height: 12),

              // Reassign sites button (second row)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  if (perms.hasPermission(PermissionKey.userUpdate))
                    _buildActionButton(context, Icons.swap_horiz, 'Передать\nучастки', Colors.deepOrangeAccent, () {
                      _showReassignDialog(context, ref);
                    }),
                  // Матрицу прав меняет только тот, кому это разрешено.
                  if (perms.hasPermission(PermissionKey.userManagePermissions))
                    _buildActionButton(context, Icons.tune, 'Права\nдоступа', Colors.blueAccent, () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PermissionEditorScreen(
                            userId: user.id,
                            userName: _getFullName(),
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ],

            const SizedBox(height: 24),

            // Data section
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Row(
                  children: [
                    Icon(Icons.list_alt, color: Theme.of(context).colorScheme.onSurface.withAlpha(140), size: 16),
                    const SizedBox(width: 6),
                    Text('Данные',
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 13, fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),

            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  _buildDataRow(context, 'ФИО', _getFullName()),
                  _buildRowDivider(context),
                  _buildDataRow(context, 'Должность', user.position ?? '—'),
                  _buildRowDivider(context),
                  _buildDataRow(context, 'Роль', user.role.title),
                  _buildRowDivider(context),
                  _buildDataRow(
                    context,
                    'Offline-доступ',
                    user.canEditOffline ? 'Включён' : 'Отключён',
                    valueColor: user.canEditOffline ? AppTheme.successGreen : AppTheme.errorRed,
                  ),
                  _buildRowDivider(context),
                  _buildDataRow(context, 'Создан', _formatDate(user.createdAt)),
                  _buildRowDivider(context),
                  _buildDataRow(
                    context,
                    'Последний вход',
                    lastSeenText,
                    valueColor: isOnline ? AppTheme.successGreen : null,
                  ),
                  // Кнопка «Последнее местоположение» — если есть координаты
                  if (hasLocation) ...[
                    _buildRowDivider(context),
                    _buildLocationRow(context, lat, lng),
                  ],
                  if (perms.hasPermission(PermissionKey.userRead)) ...[
                    _buildRowDivider(context),
                    InkWell(
                      onTap: () => _pingUserLocation(context, ref),
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: Colors.teal.withAlpha(25),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: const Icon(Icons.my_location_rounded, color: Colors.teal, size: 18),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('Запросить координаты', style: TextStyle(color: Colors.teal, fontSize: 14.5, fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Отправить запрос геопозиции на устройство',
                                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurface.withAlpha(120)),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(Icons.send_rounded, color: Colors.teal, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (perms.hasPermission(PermissionKey.actionLogRead)) ...[
                    _buildRowDivider(context),
                    InkWell(
                      onTap: () => _showUserAccountActivity(context, ref),
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: Colors.indigo.withAlpha(25),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: const Icon(Icons.manage_history_rounded, color: Colors.indigo, size: 18),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('История изменений', style: TextStyle(color: Colors.indigo, fontSize: 14.5, fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Входы, выходы и изменения профиля',
                                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurface.withAlpha(120)),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right_rounded, color: Colors.indigo, size: 20),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 40),
          ],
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
        color = AppTheme.successGreen;
        icon = Icons.check_circle_outline_rounded;
      } else if (isOnline) {
        title = 'Запрос координат отправлен';
        subtitle = 'Сотрудник онлайн — координаты обновятся через несколько секунд';
        color = AppTheme.successGreen;
        icon = Icons.check_circle_outline_rounded;
      } else if (apnsDevices > 0) {
        title = 'Push-уведомление отправлено';
        subtitle = 'Сотрудник не в сети — тихий push на $apnsDevices устр. '
            'Координаты придут, когда приложение проснётся (до 15 мин)';
        color = AppTheme.warningOrange;
        icon = Icons.notifications_active_outlined;
      } else {
        title = 'Запрос отправлен';
        subtitle = 'Координаты обновятся при следующем подключении устройства';
        color = AppTheme.primaryBlue;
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
          backgroundColor: AppTheme.warningOrange,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка: $e'), backgroundColor: AppTheme.errorRed),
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
            backgroundColor: Colors.green,
          ),
        );
      }
    } on DioException catch (e) {
      if (silentIfMissing || !context.mounted) return;
      final detail = e.response?.data is Map
          ? (e.response?.data['detail'] ?? e.message)
          : e.message;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Координаты недоступны: $detail'), backgroundColor: Colors.orange),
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
      'can_edit_offline': 'Офлайн-доступ',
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
    Color actionColor(String action) {
      switch (action) {
        case 'login':
        case 'create':
          return AppTheme.successGreen;
        case 'logout':
          return AppTheme.warningOrange;
        case 'delete':
          return AppTheme.errorRed;
        default:
          return Colors.indigo;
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

    final surfaceColor = Theme.of(context).colorScheme.surface;
    final onSurfaceColor = Theme.of(context).colorScheme.onSurface;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(ctx).size.height * 0.75,
        decoration: BoxDecoration(
          color: surfaceColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            // Grab handle
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 6),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: onSurfaceColor.withAlpha(50),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: Colors.indigo.withAlpha(25),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.manage_history_rounded, color: Colors.indigo, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'История профиля',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _getFullName(),
                          style: TextStyle(fontSize: 13, color: onSurfaceColor.withAlpha(150)),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: onSurfaceColor.withAlpha(20)),
            // Body
            Expanded(
              child: FutureBuilder<List<Map<String, dynamic>>>(
                future: ref.read(userServiceProvider).getUserActivity(user.id),
                builder: (ctx, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snap.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.error_outline_rounded, size: 48, color: AppTheme.errorRed.withAlpha(180)),
                            const SizedBox(height: 12),
                            const Text('Не удалось загрузить историю', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                            const SizedBox(height: 6),
                            Text(
                              '${snap.error}',
                              style: TextStyle(fontSize: 12, color: onSurfaceColor.withAlpha(120)),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  final items = snap.data ?? const [];
                  if (items.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.history_toggle_off_rounded, size: 48, color: onSurfaceColor.withAlpha(60)),
                            const SizedBox(height: 12),
                            const Text('Записей пока нет', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                            const SizedBox(height: 6),
                            Text(
                              'История появится после первого входа\nили изменения профиля',
                              style: TextStyle(fontSize: 13, color: onSurfaceColor.withAlpha(120)),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final row = items[i];
                      final action = row['action_type']?.toString() ?? 'update';
                      final color = actionColor(action);
                      final icon = actionIcon(action);
                      final label = row['message']?.toString() ?? actionLabels[action] ?? action;
                      final ts = formatTimestamp(row['timestamp']?.toString());
                      final actorName = row['user_name']?.toString() ?? '';
                      final changeText = buildChangeText(row);
                      final showActor = actorName.isNotEmpty && action != 'login' && action != 'logout';

                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Card(
                          elevation: 0,
                          margin: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          color: onSurfaceColor.withAlpha(12),
                          child: IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Цветная боковая полоска
                                Container(
                                  width: 4,
                                  decoration: BoxDecoration(
                                    color: color,
                                    borderRadius: const BorderRadius.only(
                                      topLeft: Radius.circular(12),
                                      bottomLeft: Radius.circular(12),
                                    ),
                                  ),
                                ),
                                // Содержимое
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        // Первая строка: иконка + название + время
                                        Row(
                                          children: [
                                            Container(
                                              width: 32,
                                              height: 32,
                                              decoration: BoxDecoration(
                                                color: color.withAlpha(25),
                                                borderRadius: BorderRadius.circular(8),
                                              ),
                                              child: Icon(icon, color: color, size: 17),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Text(
                                                label,
                                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        // Мета-информация: время и автор
                                        Row(
                                          children: [
                                            Icon(Icons.schedule_rounded, size: 13, color: onSurfaceColor.withAlpha(100)),
                                            const SizedBox(width: 4),
                                            Text(
                                              ts,
                                              style: TextStyle(fontSize: 12, color: onSurfaceColor.withAlpha(120)),
                                            ),
                                            if (showActor) ...[
                                              const SizedBox(width: 14),
                                              Icon(Icons.person_outline_rounded, size: 13, color: onSurfaceColor.withAlpha(100)),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  actorName,
                                                  style: TextStyle(fontSize: 12, color: onSurfaceColor.withAlpha(120)),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        // Детали изменений
                                        if (changeText.isNotEmpty) ...[
                                          const SizedBox(height: 8),
                                          Container(
                                            width: double.infinity,
                                            padding: const EdgeInsets.all(10),
                                            decoration: BoxDecoration(
                                              color: onSurfaceColor.withAlpha(8),
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border.all(color: onSurfaceColor.withAlpha(15)),
                                            ),
                                            child: Text(
                                              changeText,
                                              style: TextStyle(fontSize: 12.5, color: onSurfaceColor.withAlpha(160), height: 1.5),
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
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocationRow(BuildContext context, double lat, double lng) {
    return InkWell(
      onTap: () => _open2GIS(context, lat, lng),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: Colors.blue.withAlpha(25),
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(Icons.location_on_rounded, color: Colors.blue, size: 18),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Последнее местоположение', style: TextStyle(color: Colors.blue, fontSize: 14.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(
                    '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurface.withAlpha(120)),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.blue.withAlpha(22),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.open_in_new_rounded, color: Colors.blue, size: 14),
                  SizedBox(width: 4),
                  Text('2GIS', style: TextStyle(color: Colors.blue, fontSize: 12.5, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActionButton(BuildContext context, IconData icon, String label, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: color.withAlpha(30),
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: Icon(icon, color: color, size: 24),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12),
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
          Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 15)),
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
  // Edit User Dialog
  // ═══════════════════════════════════════════════════

  static void _showEditUserDialog(BuildContext context, WidgetRef ref, APIUserResponse user) {
    final usernameCtrl = TextEditingController(text: user.username);
    final emailCtrl = TextEditingController(text: user.email);
    final lastNameCtrl = TextEditingController(text: user.lastName ?? '');
    final firstNameCtrl = TextEditingController(text: user.firstName ?? '');
    final middleNameCtrl = TextEditingController(text: user.middleName ?? '');
    final phoneCtrl = TextEditingController(text: user.phoneNumber ?? '');
    final positionCtrl = TextEditingController(text: user.position ?? '');
    final notesCtrl = TextEditingController(text: '');
    UserRole selectedRole = user.role;
    bool canEditOffline = user.canEditOffline;
    bool isLoading = false;
    String? errorMessage;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Widget buildField(
            TextEditingController controller,
            String label,
            TextInputType keyboardType, {
            bool autocapitalize = true,
            int maxLines = 1,
          }) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                controller: controller,
                keyboardType: keyboardType,
                maxLines: maxLines,
                textCapitalization: autocapitalize ? TextCapitalization.words : TextCapitalization.none,
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15),
                decoration: InputDecoration(
                  labelText: label,
                  labelStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(130), fontSize: 14),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: Theme.of(context).colorScheme.onSurface.withAlpha(40)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: AppTheme.primaryBlue),
                  ),
                ),
              ),
            );
          }

          return AlertDialog(
            backgroundColor: Theme.of(context).colorScheme.surface,
            title: Text('Редактирование: ${user.username}', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600, fontSize: 16)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (errorMessage != null)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: AppTheme.errorRed.withAlpha(20),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(errorMessage!, style: const TextStyle(color: AppTheme.errorRed, fontSize: 13)),
                    ),
                  buildField(usernameCtrl, 'Логин', TextInputType.text, autocapitalize: false),
                  buildField(emailCtrl, 'Email', TextInputType.emailAddress, autocapitalize: false),
                  buildField(lastNameCtrl, 'Фамилия', TextInputType.name),
                  buildField(firstNameCtrl, 'Имя', TextInputType.name),
                  buildField(middleNameCtrl, 'Отчество', TextInputType.name),
                  buildField(phoneCtrl, 'Телефон', TextInputType.phone),
                  buildField(positionCtrl, 'Должность', TextInputType.text),
                  buildField(notesCtrl, 'Заметки', TextInputType.multiline, maxLines: 2),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      border: Border.all(color: Theme.of(context).colorScheme.onSurface.withAlpha(40)),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<UserRole>(
                        value: selectedRole,
                        isExpanded: true,
                        dropdownColor: Theme.of(context).colorScheme.surface,
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15),
                        items: UserRole.values.map((r) => DropdownMenuItem(
                          value: r,
                          child: Text(r.title),
                        )).toList(),
                        onChanged: (r) {
                          if (r != null) setDialogState(() => selectedRole = r);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Offline-доступ Switch
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(
                      border: Border.all(color: Theme.of(context).colorScheme.onSurface.withAlpha(40)),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Offline-доступ',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.onSurface,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                'Редактирование без интернета',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.onSurface.withAlpha(130),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: canEditOffline,
                          activeThumbColor: AppTheme.primaryBlue,
                          onChanged: (v) => setDialogState(() => canEditOffline = v),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isLoading ? null : () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
              ElevatedButton(
                onPressed: isLoading ? null : () async {
                  setDialogState(() { isLoading = true; errorMessage = null; });

                  try {
                    final userService = ref.read(userServiceProvider);
                    await userService.updateUserByAdmin(
                      userId: user.id,
                      username: usernameCtrl.text.trim() != user.username ? usernameCtrl.text.trim() : null,
                      email: emailCtrl.text.trim() != user.email ? emailCtrl.text.trim() : null,
                      lastName: lastNameCtrl.text.trim(),
                      firstName: firstNameCtrl.text.trim(),
                      middleName: middleNameCtrl.text.trim(),
                      phoneNumber: phoneCtrl.text.trim(),
                      position: positionCtrl.text.trim(),
                      notes: notesCtrl.text.trim().isNotEmpty ? notesCtrl.text.trim() : null,
                      role: selectedRole != user.role ? selectedRole.serverValue : null,
                      canEditOffline: canEditOffline != user.canEditOffline ? canEditOffline : null,
                    );

                    if (ctx.mounted) Navigator.pop(ctx);
                    ref.read(usersWithPresenceProvider.notifier).refresh();

                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Пользователь ${usernameCtrl.text.trim()} обновлён'),
                          backgroundColor: AppTheme.successGreen,
                        ),
                      );
                    }
                  } on DioException catch (e) {
                    final detail = e.response?.data is Map ? (e.response?.data['detail'] ?? e.message) : e.message;
                    setDialogState(() {
                      isLoading = false;
                      errorMessage = detail?.toString() ?? 'Ошибка сервера';
                    });
                  } catch (e) {
                    setDialogState(() {
                      isLoading = false;
                      errorMessage = e.toString();
                    });
                  }
                },
                style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryBlue),
                child: isLoading
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Text('Сохранить', style: TextStyle(color: Colors.white)),
              ),
            ],
          );
        },
      ),
    );
  }

  // ═══════════════════════════════════════════════════
  // Change Password Dialog
  // ═══════════════════════════════════════════════════

  static void _showChangePasswordDialog(BuildContext context, WidgetRef ref, APIUserResponse user) {
    final passwordCtrl = TextEditingController();
    bool isLoading = false;
    String? errorMessage;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            backgroundColor: Theme.of(context).colorScheme.surface,
            title: Text('Сменить пароль: ${user.username}', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600, fontSize: 16)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (errorMessage != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: AppTheme.errorRed.withAlpha(20),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(errorMessage!, style: const TextStyle(color: AppTheme.errorRed, fontSize: 13)),
                  ),
                TextField(
                  controller: passwordCtrl,
                  obscureText: true,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 15),
                  decoration: InputDecoration(
                    labelText: 'Новый пароль',
                    labelStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(130), fontSize: 14),
                    helperText: 'Минимум 8 символов, заглавная, строчная, цифра',
                    helperStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(97), fontSize: 12),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: Theme.of(context).colorScheme.onSurface.withAlpha(40)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: AppTheme.primaryBlue),
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isLoading ? null : () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
              ElevatedButton(
                onPressed: isLoading ? null : () async {
                  final password = passwordCtrl.text;
                  if (password.length < 8) {
                    setDialogState(() => errorMessage = 'Пароль должен содержать минимум 8 символов');
                    return;
                  }

                  setDialogState(() { isLoading = true; errorMessage = null; });

                  try {
                    final userService = ref.read(userServiceProvider);
                    await userService.changeUserPasswordByAdmin(
                      userId: user.id,
                      newPassword: password,
                    );

                    if (ctx.mounted) Navigator.pop(ctx);

                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Пароль ${user.username} изменён'),
                          backgroundColor: AppTheme.successGreen,
                        ),
                      );
                    }
                  } on DioException catch (e) {
                    final detail = e.response?.data is Map ? (e.response?.data['detail'] ?? e.message) : e.message;
                    setDialogState(() {
                      isLoading = false;
                      errorMessage = detail?.toString() ?? 'Ошибка сервера';
                    });
                  } catch (e) {
                    setDialogState(() {
                      isLoading = false;
                      errorMessage = e.toString();
                    });
                  }
                },
                style: ElevatedButton.styleFrom(backgroundColor: AppTheme.warningOrange),
                child: isLoading
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Text('Сменить', style: TextStyle(color: Colors.white)),
              ),
            ],
          );
        },
      ),
    );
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
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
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
                                    backgroundColor: AppTheme.successGreen,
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
                                    backgroundColor: AppTheme.errorRed,
                                  ),
                                );
                              }
                            } catch (e) {
                              setDialogState(() => isLoading = false);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Ошибка: $e'), backgroundColor: AppTheme.errorRed),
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
