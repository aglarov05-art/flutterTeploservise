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

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  APIUserResponse? _currentUser;
  bool _isLoading = true;
  bool _showPipes = true;

  @override
  void initState() {
    super.initState();
    _loadCurrentUser();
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

  Future<void> _confirmDeleteAllDocs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title: Row(children: [
          Icon(Icons.warning_amber, color: Colors.red, size: 28),
          const SizedBox(width: 8),
          Text('Удалить ВСЕ документы?', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 18)),
        ]),
        content: Text(
          'Будут удалены ВСЕ платёжные документы и кассирские операции. '
          'Это действие необратимо!\n\n'
          'После удаления загрузите данные заново через Импорт XLS.',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(180)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('УДАЛИТЬ ВСЁ', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.delete('/payment-documents/delete-all', queryParameters: {'confirm': 'YES'});
      final data = resp.data as Map<String, dynamic>? ?? {};
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('🗑️ Удалено: ${data['deleted_documents'] ?? 0} документов, ${data['deleted_operations'] ?? 0} операций'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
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
  Future<void> _fixDeclaredPeriods() async {
    final dio = ref.read(dioProvider);

    // ── Шаг 1: предпросмотр ──
    showDialog(
      context: context,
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
      if (mounted) Navigator.pop(context);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('❌ Не удалось проверить: ${_dioMessage(e)}'),
          backgroundColor: Colors.red,
        ));
      }
      return;
    }
    if (mounted) Navigator.pop(context);
    if (!mounted) return;

    final found = (preview['found'] as num?)?.toInt() ?? 0;
    final accounts = (preview['accounts_affected'] as num?)?.toInt() ?? 0;
    final items = (preview['items'] as List? ?? []).cast<Map<String, dynamic>>();

    if (found == 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('✅ Все периоды оплаты соответствуют зачёту — править нечего'),
        backgroundColor: Colors.green,
      ));
      return;
    }

    // ── Шаг 2: показываем КАЖДУЮ правку и просим подтверждение ──
    final confirmed = await showDialog<bool>(
      context: context,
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
                      final amount =
                          (it['amount'] as num?)?.toDouble() ?? 0;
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
                                  color:
                                      Theme.of(ctx).colorScheme.onSurface),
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
    if (confirmed != true || !mounted) return;

    // ── Шаг 3: применяем ──
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final resp = await dio.post(
        '/payment-documents/operations/fix-declared-periods',
        data: {'apply': true},
      );
      final data = (resp.data as Map).cast<String, dynamic>();
      if (mounted) Navigator.pop(context);
      if (!mounted) return;

      final changed = (data['changed'] as num?)?.toInt() ?? 0;
      final problems = (data['problems'] as List? ?? []).length;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(problems == 0
            ? '🔧 Исправлено операций: $changed'
            : '🔧 Исправлено: $changed. Без точного периода осталось: $problems '
              '(платежи в аванс или входящий долг)'),
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 5),
      ));
    } catch (e) {
      if (mounted) Navigator.pop(context);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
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

  Future<void> _handleFullSync() async {
    // Показать диалог загрузки
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        content: Row(
          children: [
            const CircularProgressIndicator(color: AppTheme.primaryBlue),
            const SizedBox(width: 24),
            Expanded(
              child: Text(
                'Загрузка данных с сервера...',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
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

      // 1. Очищаем кэш
      await syncRepo.clearAllCachedData();

      // 2. Загружаем все данные заново
      await Future.wait([
        bhService.getAllBoilerHouses(),
        locService.getAllSavedLocations(),
        incService.getAllIncidents(),
      ]);

      if (mounted) {
        Navigator.pop(context); // закрыть диалог загрузки
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Все данные загружены с сервера'),
            backgroundColor: AppTheme.successGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context); // закрыть диалог загрузки
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ Ошибка: $e'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  String _getInitials(APIUserResponse user) {
    final first = user.firstName?.trim() ?? '';
    final last = user.lastName?.trim() ?? '';
    if (first.isNotEmpty && last.isNotEmpty) {
      return '${first[0]}${last[0]}'.toUpperCase();
    }
    if (user.username.isNotEmpty) {
      return user.username.substring(0, user.username.length >= 2 ? 2 : 1).toUpperCase();
    }
    return '?';
  }



  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        leading: IconButton(
          icon: Icon(Icons.close, color: Theme.of(context).colorScheme.onSurface, size: 22),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Настройки',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600)),
        centerTitle: true,
        actions: [
          if (_currentUser != null) _buildUserBadge(),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.primaryBlue))
          : _buildContent(),
    );
  }

  Widget _buildUserBadge() {
    final user = _currentUser!;
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                user.username,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                user.role.title,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
                  fontSize: 11,
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
          Container(
            width: 32,
            height: 32,
            decoration: const BoxDecoration(
              color: AppTheme.primaryBlue,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Text(
              _getInitials(user),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      children: [
        // ═══════ Отображение ═══════
        _buildSectionHeader('Отображение'),
        const SizedBox(height: 8),
        _buildCard([
          // Показать трубы
          _buildToggleRow(
            icon: Icons.route,
            iconColor: Colors.tealAccent,
            title: 'Показать трубы',
            subtitle: 'Отображение теплотрасс на карте',
            value: _showPipes,
            onChanged: (v) => setState(() => _showPipes = v),
          ),
          _buildDivider(),
          // Тема приложения
          _buildThemeSelector(),
          _buildDivider(),
          // Подложка карты
          _buildMapTileSelector(),
          _buildDivider(),
          // Настройка кнопок и меню
          _buildNavRow(
            icon: Icons.tune,
            iconColor: Colors.purpleAccent,
            title: 'Настройка кнопок и меню',
            subtitle: 'Выберите быстрые действия и порядок элементов',
            onTap: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Настройка кнопок скоро появится')),
              );
            },
          ),
          _buildDivider(),
          // Настройка отслеживаний действий
          _buildNavRow(
            icon: Icons.power_settings_new,
            iconColor: AppTheme.primaryBlue,
            title: 'Настройка отслеживаний действий',
            subtitle: 'Управляйте типами событий журнала',
            onTap: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Настройка отслеживаний скоро появится')),
              );
            },
          ),
        ]),
        _buildSectionFooter('Управление отображением элементов на карте'),

        const SizedBox(height: 24),

        // ═══════ Суперадмин (владелец сервиса) ═══════
        // Раздел только для is_superadmin: заведение новых управляющих
        // компаний. Обычный админ своей организации его не видит — и не
        // прошёл бы проверку на сервере (403).
        if (TenantService.isSuperadmin) ...[
          _buildSectionHeader('Сервис'),
          const SizedBox(height: 8),
          _buildCard([
            _buildNavRow(
              icon: Icons.apartment_outlined,
              iconColor: AppTheme.successGreen,
              title: 'Организации',
              subtitle: 'Подключение новых управляющих компаний',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const OrganizationsScreen()),
                );
              },
            ),
          ]),
          _buildSectionFooter(
              'Данные организаций изолированы друг от друга'),
          const SizedBox(height: 24),
        ],

        // ═══════ Лицевые счета ═══════
        // Своё право (account.create), а не права на обмен данными:
        // счета создаются здесь, а шаблонами ГИС ниже только обмениваются.
        if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.accountCreate)) ...[
          _buildSectionHeader('Лицевые счета'),
          const SizedBox(height: 8),
          _buildCard([
            _buildNavRow(
              icon: Icons.playlist_add,
              iconColor: Colors.indigo,
              title: 'Лицевые счета по квартирам',
              subtitle: 'Массовое создание сразу по домам котельных или из таблицы',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AccountsMassScreen()),
                );
              },
            ),
          ]),
          _buildSectionFooter(
              'Дома, где счета уже созданы, снимаются автоматически'),
          const SizedBox(height: 24),
        ],

        // ═══════ Обмен данными и ГИС ЖКХ ═══════
        // Обмен официальными шаблонами портала и импорт выгрузок. Видно тем,
        // у кого есть хотя бы одно из прав на обмен данными.
        if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.dataExport) ||
            ref.watch(permissionStateProvider).hasPermission(PermissionKey.dataImport)) ...[
          _buildSectionHeader('Обмен данными и ГИС ЖКХ'),
          const SizedBox(height: 8),
          _buildCard([
            _buildNavRow(
              icon: Icons.account_balance_outlined,
              iconColor: Colors.teal,
              title: 'Интеграция с ГИС ЖКХ',
              subtitle: 'Выгрузка и загрузка шаблонов МКД, ЛС, ПД, квитирования',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'ГИС ЖКХ', child: const GisScreen())),
                );
              },
            ),
            if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.dataImport)) ...[
              _buildDivider(),
              _buildNavRow(
                icon: Icons.cloud_upload_outlined,
                iconColor: const Color(0xFF00A8CC),
                title: 'Импорт данных',
                subtitle: 'Загрузка котельных, домов и архивов (JSON, ZIP)',
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => OfflineGuard(
                        feature: 'Импорт данных',
                        child: const DataImportScreen(),
                      ),
                    ),
                  );
                },
              ),
            ],
          ]),
          _buildSectionFooter(
              'Официальные шаблоны ГИС ЖКХ и импорт данных из выгрузок'),
          const SizedBox(height: 24),
        ],

        // ═══════ Пользователи и жильцы ═══════
        // Заголовок прячем вместе с содержимым: без прав на людей и жильцов
        // осталась бы подпись над пустой карточкой.
        if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.userRead) ||
            ref.watch(permissionStateProvider).hasPermission(PermissionKey.residentRead)) ...[
        _buildSectionHeader('Пользователи и жильцы'),
        const SizedBox(height: 8),
        _buildCard([
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.userRead))
            _buildNavRow(
              icon: Icons.people_outline,
              iconColor: AppTheme.primaryBlue,
              title: 'Управление пользователями',
              subtitle: 'Создание, блокировка и выдача ролей',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const UserManagementScreen()),
                );
              },
            ),
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.userRead) &&
              ref.watch(permissionStateProvider).hasPermission(PermissionKey.residentRead))
            _buildDivider(),
          // Жильцы — своё право. Раньше пункт был открыт всем, кто дошёл до
          // настроек, а эндпоинты /residents вообще не проверяли права.
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.residentRead))
            _buildNavRow(
              icon: Icons.people_outline,
              iconColor: Colors.amber,
              title: 'Управление жильцами',
              subtitle: 'Добавление, редактирование, блокировка жильцов',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ResidentsManagementScreen()),
                );
              },
            ),
        ]),
        _buildSectionFooter('Управление учётными записями и жильцами домов'),

        const SizedBox(height: 24),
        ],

        // ═══════ Биллинг и начисления ═══════
        _buildSectionHeader('Биллинг и начисления'),
        const SizedBox(height: 8),
        _buildCard([
          _buildNavRow(
            icon: Icons.price_change_outlined,
            iconColor: Colors.deepOrange,
            title: 'Тарифы',
            subtitle: 'Управление тарифами по услугам (отопление, ГВС, ТБО и др.)',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const TariffsScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.add_business_outlined,
            iconColor: Colors.indigo,
            title: 'Дополнительные услуги',
            subtitle: 'Автостоянка, видеонаблюдение и другие услуги: '
                'справочник и подключение лицевым счетам',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ExtraServicesScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.calculate_outlined,
            iconColor: Colors.purple,
            title: 'Начисления',
            subtitle: 'Массовое начисление по тарифам за период',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const BillingScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.receipt_long,
            iconColor: Colors.teal,
            title: 'Квитанции',
            subtitle: 'Формирование и массовая печать квитанций ЖКУ',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ReceiptGenerationScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.archive,
            iconColor: Colors.blueGrey,
            title: 'Архив начислений',
            subtitle: 'Помесячные архивы, просмотр и экспорт',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Архивы', child: const ArchivesScreen())),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.account_balance_outlined,
            iconColor: Colors.indigo,
            title: 'Реквизиты организаций',
            subtitle: 'Управление БИК, расчётными счетами, ИНН',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const OrgRequisitesScreen()),
              );
            },
          ),
        ]),
        _buildSectionFooter('Тарифы, начисления, квитанции и архивы'),

        const SizedBox(height: 24),

        // ═══════ Платёжные документы ═══════
        _buildSectionHeader('Платёжные документы'),
        const SizedBox(height: 8),
        _buildCard([
          _buildNavRow(
            icon: Icons.receipt_long_outlined,
            iconColor: Colors.deepPurple,
            title: 'Платежные документы',
            subtitle: 'Просмотр начислений и долгов по лицевым счетам',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const PaymentDocumentsScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.monitor_heart_outlined,
            iconColor: Colors.redAccent,
            title: 'Монитор активности',
            subtitle: 'Анализ платежной дисциплины жильцов',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Монитор активности', child: const ActivityMonitorScreen())),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.file_upload_outlined,
            iconColor: Colors.teal,
            title: 'Импорт XLS',
            subtitle: 'Загрузка лицевых счетов и платежных документов из файла',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Импорт', child: const ImportXlsScreen())),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.history_edu,
            iconColor: Colors.amber,
            title: 'Аудит операций',
            subtitle: 'История изменений лицевых счетов и платёжных документов',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Аудит финансов', child: const AuditFinanceScreen())),
              );
            },
          ),
          // Правка журнала кассира — по праву на изменение лицевых счетов.
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.accountUpdate)) ...[
            _buildDivider(),
            _buildNavRow(
              icon: Icons.rule,
              iconColor: Colors.amber,
              title: 'Пересчитать периоды оплаты',
              subtitle: 'Исправляет «Оплачено за» в чеках прошлых платежей',
              onTap: () => _fixDeclaredPeriods(),
            ),
          ],
          // Право то же, что проверяет эндпоинт /delete-all (account.create):
          // иначе кнопка скрылась бы у тех, кому сервер разрешает.
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.accountCreate)) ...[
            _buildDivider(),
            _buildNavRow(
              icon: Icons.delete_forever,
              iconColor: Colors.red,
              title: 'Удалить все документы',
              subtitle: 'Полная очистка платёжных документов и операций',
              onTap: () => _confirmDeleteAllDocs(),
            ),
          ],
        ]),
        _buildSectionFooter('Просмотр, анализ и загрузка платёжных документов'),

        const SizedBox(height: 24),

        // ═══════ Абоненты и услуги ═══════
        _buildSectionHeader('Абоненты и услуги'),
        const SizedBox(height: 8),
        _buildCard([
          _buildNavRow(
            icon: Icons.card_giftcard,
            iconColor: Colors.teal,
            title: 'Льготы',
            subtitle: 'Управление льготами абонентов по категориям',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const BenefitsScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.monetization_on,
            iconColor: Colors.deepPurple,
            title: 'Субсидии',
            subtitle: 'Назначение и управление субсидиями абонентов',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SubsidiesScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.speed,
            iconColor: Colors.orange,
            title: 'Показания счётчиков',
            subtitle: 'Ввод показаний газа, электричества, воды',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const MeterReadingsScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.mail_outline,
            iconColor: Colors.red,
            title: 'Уведомления о задолженности',
            subtitle: 'Формирование претензий и уведомлений должникам',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const DebtNoticesScreen()),
              );
            },
          ),
        ]),
        _buildSectionFooter('Льготы, субсидии, счётчики и уведомления'),

        const SizedBox(height: 24),

        // ═══════ Реестры и отчёты ═══════
        _buildSectionHeader('Аналитика'),
        const SizedBox(height: 8),
        _buildCard([
          _buildNavRow(
            icon: Icons.assessment_outlined,
            iconColor: Colors.blueGrey,
            title: 'Реестры и отчёты',
            subtitle: 'Оборотные ведомости, реестры, списки неплательщиков',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Отчёты', child: const ReportsScreen())),
              );
            },
          ),
          _buildDivider(),
          _buildNavRow(
            icon: Icons.auto_graph,
            iconColor: Colors.deepPurple,
            title: 'Конструктор отчётов',
            subtitle: 'Настраиваемые аналитические отчёты',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => OfflineGuard(feature: 'Конструктор отчётов', child: const CustomReportScreen())),
              );
            },
          ),
        ]),
        _buildSectionFooter('Формирование отчётов и аналитика'),

        const SizedBox(height: 24),

        // ═══════ Справочники (адреса и управляющие компании) ═══════
        if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.savedLocationRead) ||
            ref.watch(permissionStateProvider).hasPermission(PermissionKey.managementCompanyRead)) ...[
          _buildSectionHeader('Справочники'),
          const SizedBox(height: 8),
          _buildCard([
            if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.savedLocationRead))
              _buildNavRow(
                icon: Icons.home_work_outlined,
                iconColor: Colors.cyan,
                title: 'База адресов',
                subtitle: 'Дома без привязки к котельной',
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AddressBookScreen()),
                  );
                },
              ),
            if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.savedLocationRead) &&
                ref.watch(permissionStateProvider).hasPermission(PermissionKey.managementCompanyRead))
              _buildDivider(),
            if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.managementCompanyRead))
              _buildNavRow(
                icon: Icons.business_rounded,
                iconColor: const Color(0xFF00B894),
                title: 'Управляющие компании',
                subtitle: 'Список УК, контакты и привязанные дома',
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ManagementCompanyListScreen()),
                  );
                },
              ),
          ]),
          _buildSectionFooter('База адресов и управляющие компании'),
          const SizedBox(height: 24),
        ],

        // ═══════ Синхронизация ═══════
        _buildSectionHeader('Синхронизация'),
        const SizedBox(height: 8),
        _buildCard([
          _buildActionRow(
            icon: Icons.cloud_download_outlined,
            iconColor: Colors.orangeAccent,
            title: 'Загрузить все данные с сервера',
            onTap: _handleFullSync,
          ),
          // OFFLINE: очередь неотправленных изменений и данные без сети.
          Builder(builder: (context) {
            final counts = ref.watch(pendingCountsProvider).value ?? const PendingCounts();
            return _buildNavRow(
              icon: counts.problems > 0 ? Icons.sync_problem : Icons.cloud_sync_outlined,
              iconColor: counts.problems > 0 ? AppTheme.errorRed : Colors.blueAccent,
              title: 'Очередь синхронизации',
              subtitle: counts.isEmpty
                  ? 'Всё отправлено · данные для работы без сети'
                  : 'Не отправлено: ${pluralChanges(counts.unsynced)}'
                      '${counts.problems > 0 ? ' · ошибок: ${counts.problems}' : ''}',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SyncQueueScreen()),
              ),
            );
          }),
          if (ref.watch(permissionStateProvider).isAdmin) ...[
            _buildDivider(),
            _buildNavRow(
              icon: Icons.hub_outlined,
              iconColor: Colors.teal,
              title: 'Диагностика WebSocket',
              subtitle: 'Активные подключения, устройства и очереди доставки',
              onTap: _showWebSocketStatsDialog,
            ),
          ],
        ]),
        _buildSectionFooter('Полная пересинхронизация данных с сервером'),

        const SizedBox(height: 24),

        // ═══════ Аккаунт ═══════
        _buildSectionHeader('Аккаунт'),
        const SizedBox(height: 8),
        _buildCard([
          _buildNavRow(
            icon: Icons.person_outline,
            iconColor: AppTheme.successGreen,
            title: 'Профиль',
            subtitle: 'Просмотр и редактирование профиля',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ProfileScreen()),
              );
            },
          ),
          _buildDivider(),
          _buildActionRow(
            icon: Icons.logout,
            iconColor: AppTheme.errorRed,
            title: 'Выйти из аккаунта',
            titleColor: AppTheme.errorRed,
            onTap: _handleLogout,
          ),
        ]),

        const SizedBox(height: 40),
      ],
    );
  }

  // ─────────────────────────────────────────────────
  // UI Building Blocks
  // ─────────────────────────────────────────────────

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
          fontSize: 13,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _buildSectionFooter(String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 8),
      child: Text(
        text,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withAlpha(97),
          fontSize: 12,
        ),
      ),
    );
  }

  Widget _buildCard(List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }

  Widget _buildDivider() {
    return Divider(
      height: 1,
      color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
      indent: 52,
      endIndent: 16,
    );
  }

  Widget _buildToggleRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(icon, color: iconColor, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16)),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12)),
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

  Widget _buildThemeSelector() {
    final currentTheme = ref.watch(themeControllerProvider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Тема приложения',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16)),
          const SizedBox(height: 2),
          Text('Системная, светлая или тёмная тема',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12)),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                _buildThemeButton('Система', ThemePreference.system, currentTheme),
                _buildThemeButton('Светлая', ThemePreference.light, currentTheme),
                _buildThemeButton('Тёмная', ThemePreference.dark, currentTheme),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThemeButton(String label, ThemePreference pref, ThemePreference currentTheme) {
    final isSelected = currentTheme == pref;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Expanded(
      child: GestureDetector(
        onTap: () => ref.read(themeControllerProvider.notifier).setTheme(pref),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark ? Theme.of(context).colorScheme.onSurface.withAlpha(30) : Colors.black.withAlpha(20))
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: isSelected
                  ? Theme.of(context).colorScheme.onSurface
                  : Theme.of(context).colorScheme.onSurface.withAlpha(140),
              fontSize: 14,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMapTileSelector() {
    final currentSource = ref.watch(mapTileSourceProvider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Подложка карты',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16)),
          const SizedBox(height: 2),
          Text('Выберите стиль карты',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12)),
          const SizedBox(height: 12),
          SizedBox(
            height: 90,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: mapTileDisplayOptions.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final option = mapTileDisplayOptions[index];
                return _buildTileOption(option, currentSource);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTileOption(MapTileDisplayInfo option, MapTileSource currentSource) {
    final isSelected = currentSource == option.source;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: () => ref.read(mapTileSourceProvider.notifier).setSource(option.source),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 100,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          color: isSelected
              ? (isDark ? Theme.of(context).colorScheme.onSurface.withAlpha(30) : Colors.black.withAlpha(20))
              : Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(10),
          border: isSelected
              ? Border.all(color: AppTheme.primaryBlue, width: 2)
              : Border.all(color: Colors.transparent, width: 2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(option.icon, style: const TextStyle(fontSize: 22)),
            const SizedBox(height: 4),
            Text(
              option.displayName,
              style: TextStyle(
                color: isSelected
                    ? Theme.of(context).colorScheme.onSurface
                    : Theme.of(context).colorScheme.onSurface.withAlpha(140),
                fontSize: 11,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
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

  Widget _buildNavRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(icon, color: iconColor, size: 24),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12)),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurface.withAlpha(97), size: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildActionRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    Color? titleColor,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(icon, color: iconColor, size: 24),
            const SizedBox(width: 12),
            Text(
              title,
              style: TextStyle(
                color: titleColor ?? Theme.of(context).colorScheme.onSurface,
                fontSize: 16,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
  Future<void> _showWebSocketStatsDialog() {
    return showWebSocketDiagnosticsSheet(context);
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
