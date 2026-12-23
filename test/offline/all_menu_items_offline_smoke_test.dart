import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/incident_form_screen.dart';
import 'package:teploservice_flutter/screens/permission_editor_screen.dart';
import 'package:teploservice_flutter/screens/account_deletion_screen.dart';
import 'package:teploservice_flutter/screens/accounts_list_screen.dart';
import 'package:teploservice_flutter/screens/accounts_mass_screen.dart';
import 'package:teploservice_flutter/screens/action_log_list_screen.dart';
import 'package:teploservice_flutter/screens/receipt_diagnostics_screen.dart';
import 'package:teploservice_flutter/screens/receipt_reconcile_screen.dart';
import 'package:teploservice_flutter/screens/activity_monitor_screen.dart';
import 'package:teploservice_flutter/screens/address_book_screen.dart';
import 'package:teploservice_flutter/screens/address_compare_screen.dart';
import 'package:teploservice_flutter/screens/announcements_management_screen.dart';
import 'package:teploservice_flutter/screens/archives_screen.dart';
import 'package:teploservice_flutter/screens/audit_finance_screen.dart';
import 'package:teploservice_flutter/screens/backups_screen.dart';
import 'package:teploservice_flutter/screens/benefits_screen.dart';
import 'package:teploservice_flutter/screens/billing_screen.dart';
import 'package:teploservice_flutter/screens/custom_report_screen.dart';
import 'package:teploservice_flutter/screens/data_import_screen.dart';
import 'package:teploservice_flutter/screens/debt_notices_screen.dart';
import 'package:teploservice_flutter/screens/dossier_review_queue_screen.dart';
import 'package:teploservice_flutter/screens/extra_services_screen.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';
import 'package:teploservice_flutter/screens/hidden_users_screen.dart';
import 'package:teploservice_flutter/screens/import_center/import_center_screen.dart';
import 'package:teploservice_flutter/screens/import_xls_screen.dart';
import 'package:teploservice_flutter/screens/incident_reports_screen.dart';
import 'package:teploservice_flutter/screens/legal_info_screen.dart';
import 'package:teploservice_flutter/screens/management_company_list_screen.dart';
import 'package:teploservice_flutter/screens/meters/meter_bulk_readings_screen.dart';
import 'package:teploservice_flutter/screens/meters/meters_screen.dart';
import 'package:teploservice_flutter/screens/off_balance_screen.dart';
import 'package:teploservice_flutter/screens/org_requisites_screen.dart';
import 'package:teploservice_flutter/screens/organizations_screen.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';
import 'package:teploservice_flutter/screens/profile_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/screens/reports/payments_register_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/screens/residents_management_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/screens/settings/settings_category_screen.dart';
import 'package:teploservice_flutter/screens/subsidies_screen.dart';
import 'package:teploservice_flutter/screens/sync_queue_screen.dart';
import 'package:teploservice_flutter/screens/tariffs_screen.dart';
import 'package:teploservice_flutter/screens/whatsapp_broadcast_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_cache_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/offline_guard.dart';

import 'package:teploservice_flutter/widgets/ios_ui.dart';
import 'package:teploservice_flutter/widgets/review_common_widgets.dart';
import 'package:teploservice_flutter/widgets/websocket_diagnostics_sheet.dart';
import 'fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    isAdmin: true,
    permissions: {for (final key in PermissionKey.allKeys) key: true},
  );
}

final _employee = APIUserResponse(
  id: 7,
  organizationId: 1,
  username: 'admin',
  fullName: 'Петрова Анна',
  email: 'a@example.test',
  role: UserRole.admin,
  createdAt: '2026-01-01T00:00:00Z',
  canEditOffline: true,
);
// Пункты меню карты, категорий настроек и организации. Каждый экран
// открывается впервые с уже отключённой сетью в отдельном ProviderScope.
const _screens = <Widget>[
  ProfileScreen(),
  IncidentFormScreen(presetTitle: 'Авария в тепловой камере'),
  PermissionEditorScreen(userId: 7, userName: 'Свои права'),
  PermissionEditorScreen(userId: 8, userName: 'Права коллеги'),
  SettingsScreen(),
  SettingsScreen(standaloneCategoryId: 'documents'),
  SettingsScreen(standaloneCategoryId: 'billing'),
  SettingsScreen(standaloneCategoryId: 'subscribers'),
  SettingsScreen(standaloneCategoryId: 'analytics'),
  SettingsScreen(standaloneCategoryId: 'gis_exchange'),
  SettingsScreen(standaloneCategoryId: 'people_orgs'),
  SettingsScreen(standaloneCategoryId: 'appearance'),
  SettingsScreen(standaloneCategoryId: 'sync_network'),
  SettingsScreen(standaloneCategoryId: 'about_legal'),
  ActionLogListScreen(),
  ReceiptReconcileScreen(),
  ReceiptDiagnosticsScreen(),
  ReportsScreen(),
  IncidentReportsScreen(),
  CustomReportScreen(),
  PaymentsRegisterScreen(),
  ArchivesScreen(),
  OffBalanceScreen(),
  ActivityMonitorScreen(),
  AuditFinanceScreen(),
  AccountsMassScreen(),
  GisScreen(),
  ImportCenterScreen(),
  ImportXlsScreen(),
  DataImportScreen(),
  AddressCompareScreen(),
  BackupsScreen(
    organization: OrganizationResponse(
      id: 1,
      name: 'Тест',
      isActive: true,
      usersCount: 1,
    ),
  ),
  OrganizationsScreen(),
  TariffsScreen(),
  ExtraServicesScreen(),
  BillingScreen(),
  ReceiptGenerationScreen(),
  OrgRequisitesScreen(),
  PaymentDocumentsScreen(),
  AccountsListScreen(),
  BenefitsScreen(),
  SubsidiesScreen(),
  MetersScreen(),
  MeterBulkReadingsScreen(),
  DebtNoticesScreen(),
  UserManagementScreen(),
  ResidentsManagementScreen(),
  DossierReviewQueueScreen(),
  AnnouncementsManagementScreen(),
  WhatsappBroadcastScreen(),
  AddressBookScreen(),
  ManagementCompanyListScreen(),
  SyncQueueScreen(),
  HiddenUsersScreen(),
  LegalInfoScreen(mode: LegalInfoMode.privacy),
  LegalInfoScreen(mode: LegalInfoMode.terms),
  LegalInfoScreen(mode: LegalInfoMode.support),
  AccountDeletionScreen(),
];

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await TenantService.setOrganization(1, isSuperadmin: true);
    await UserCacheService.saveUser(_employee);
  });
  tearDown(() async {
    await UserCacheService.clear();
    await TenantService.clear();
  });

  for (final width in [1280, 390]) {
    for (final complete in [true, false]) {
      for (final screen in [
        ..._screens,
        const WebSocketDiagnosticsSheet(),
        UserProfileScreen(user: _employee),
        for (final type in const [
          'turnover',
          'debtors',
          'house_summary',
          'monthly',
          'debt_aging',
          'receipts',
          'benefit_stats',
        ])
          ReportsScreen(initialReportType: type),
      ]) {
        final mode = switch (screen) {
          PermissionEditorScreen() => screen.userName,
          ReportsScreen() => screen.initialReportType,
          SettingsScreen() => screen.standaloneCategoryId,
          LegalInfoScreen() => screen.mode.name,
          _ => null,
        };
        testWidgets(
          'Автономный запуск $width ${screen.runtimeType} ${mode ?? ""} ${complete ? "после загрузки" : "в процессе загрузки"}',
          (tester) async {
            tester.view.physicalSize = Size(
              width.toDouble(),
              width == 390 ? 844 : 900,
            );
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final db = AppDatabase.forTesting(NativeDatabase.memory());
            addTearDown(db.close);
            final store = OfflineCacheStore(db, organizationId: 1);
            final adapter = FakeAdapter();
            final dio = fakeDio(adapter)
              ..interceptors.add(
                OfflineCacheInterceptor(() => store, () => true),
              );
            addTearDown(() => dio.close(force: true));
            await tester.runAsync(() async {
              await db.transaction(() async {
                if (!complete) return;
                for (final section
                    in OfflineCollections.bootstrap.values
                        .map((s) => OfflineCacheStore.warmSection(s.$1))
                        .whereType<String>()
                        .toSet()) {
                  await store.markWarmed(section);
                }
                for (final section in [
                  'all',
                  'locations',
                  'tariffs',
                  'org_requisites',
                  'users',
                  'payment_documents_full',
                  'management_companies',
                  'presets',
                ]) {
                  await store.markWarmed(section);
                }
                await db
                    .into(db.savedLocations)
                    .insert(
                      const SavedLocationsCompanion(
                        id: Value(1),
                        backendId: Value(1),
                        isStub: Value(false),
                        name: Value('Мира 19'),
                      ),
                    );
                await store.putRecords(OfflineCollections.user, [
                  OfflineRecord('7', _employee.toJson()),
                ]);
                await store.putRecords(OfflineCollections.account, [
                  const OfflineRecord('1', {
                    'id': 1,
                    'location_id': 1,
                    'account_number': '001',
                    'fio': 'Петров',
                  }, parentId: 1),
                ]);
                await store.putRecords(OfflineCollections.paymentDocument, [
                  const OfflineRecord('8', {
                    'id': 8,
                    'account_id': 1,
                    'account_number': '001',
                    'location_id': 1,
                    'fio': 'Петров',
                    'period_date': '2026-01-01',
                    'total_debt_start': 0,
                    'total_charged': 500,
                    'total_recalc': 0,
                    'total_paid': 150,
                    'total_debt_end': 350,
                    'charged_heating': 500,
                    'paid_heating': 150,
                    'debt_heating_end': 350,
                  }, parentId: 1),
                ]);
                await store.putHttp(
                  OfflineCacheInterceptor.cacheKey(
                    RequestOptions(
                      baseUrl: dio.options.baseUrl,
                      path: '/receipt-reconcile/diagnostics',
                    ),
                  ),
                  '/receipt-reconcile/diagnostics',
                  '{"items":[],"total":0}',
                  200,
                );
                await store.putHttp(
                  OfflineCacheInterceptor.cacheKey(
                    RequestOptions(
                      baseUrl: dio.options.baseUrl,
                      path: '/organizations/',
                      queryParameters: {'include_inactive': true},
                    ),
                  ),
                  '/organizations',
                  '[{"id":1,"name":"Тестовая УК","is_active":true,"users_count":1}]',
                  200,
                );
              });
            });

            // Единственная копия профиля хранится на устройстве. Прямой
            // запрос /users/me без сети должен приводить к провалу теста.
            final container = ProviderContainer(
              overrides: [
                databaseProvider.overrideWithValue(db),
                dioProvider.overrideWithValue(dio),
                offlineCacheStoreProvider.overrideWithValue(store),
                connectivityProvider.overrideWithValue(
                  const AsyncData([ConnectivityResult.none]),
                ),
                isOfflineProvider.overrideWithValue(true),
                permissionStateProvider.overrideWith(_Permissions.new),
                serverReachabilityProvider.overrideWith(
                  () => ServerReachabilityNotifier(() async => false),
                ),
              ],
            );
            addTearDown(container.dispose);
            await container
                .read(offlineIdentityProvider.notifier)
                .activate(_employee.id);
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  theme: AppTheme.darkTheme,
                  supportedLocales: const [Locale('ru')],
                  localizationsDelegates: GlobalMaterialLocalizations.delegates,
                  home: OfflineGuard(child: screen),
                ),
              ),
            );
            // Прокручиваем задержки поиска, загрузки и показа баннера. У ряда
            // экранов постоянно активна анимация, поэтому не используем settle.
            for (final ms in [0, 100, 500, 3000, 100]) {
              await tester.pump(Duration(milliseconds: ms));
            }
            void verify(String tab) {
              final strings = tester
                  .widgetList<Text>(find.byType(Text))
                  .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '');
              final errors = strings
                  .where(
                    (s) => RegExp(
                      r'Не удалось|Ошибка |DioException|type .+ is not a subtype|[Ee]xception:|[Nn]ull check operator|недоступн.+сети|Завершите синхронизацию|сбой соединения|нет подключения|подключитесь|отсутствует подключение|не загружены|нет соединения',
                      caseSensitive: false,
                    ).hasMatch(s),
                  )
                  .toList();
              if (complete) {
                expect(errors, isEmpty, reason: 'Сбой открытия $tab');
              }
              expect(
                strings.where(
                  (value) => RegExp(
                    r'DioException|SocketException|FormatException|StateError:|type .+ is not a subtype|Null check operator',
                  ).hasMatch(value),
                ),
                isEmpty,
              );
              expect(find.textContaining('DioException'), findsNothing);
              expect(adapter.calls, isEmpty);
            }

            verify('first');
            if (screen is ProfileScreen ||
                (screen is SettingsScreen &&
                    screen.standaloneCategoryId == null)) {
              expect(find.text(_employee.fullName!), findsWidgets);
            }
            if (screen is ProfileScreen) {
              expect(find.text(_employee.username), findsWidgets);
              expect(find.text('ВАШИ ПРАВА И ДОСТУП'), findsOneWidget);
              expect(find.text('Требуется интернет'), findsNWidgets(2));
              expect(find.byIcon(Icons.camera_alt_rounded), findsNothing);
            }
            if (screen is PermissionEditorScreen) {
              expect(find.byType(SwitchListTile), findsNothing);
              expect(
                find.textContaining('только для чтения'),
                screen.userId == 7 ? findsOneWidget : findsNothing,
              );
              if (screen.userId == 8) {
                expect(
                  find.textContaining('Права сотрудника появятся'),
                  findsOneWidget,
                );
              }
            }
            if (screen is ActivityMonitorScreen && !complete) {
              // Пустой кэш не означает, что во всех категориях ноль ЛС.
              expect(find.text('Злостные'), findsNothing);
              expect(
                find.textContaining('Завершите синхронизацию'),
                findsOneWidget,
              );
              await tester.tap(find.text('Повторить'));
              await tester.pumpAndSettle();
              verify('Повторить');
              expect(find.text('Ошибка загрузки'), findsOneWidget);
              expect(find.text('Повторить').hitTestable(), findsOneWidget);
            }
            final labels = switch (screen) {
              ActivityMonitorScreen() when complete => [
                'Нерегулярные',
                'Стабильные',
                'Обещали',
                'Досудебка / Суд',
                'Суд. решения',
                'Злостные',
              ],
              WhatsappBroadcastScreen() => [
                'Рассылки',
                'Диалоги',
                'По месяцам',
                'Получатели',
              ],
              OffBalanceScreen() => [
                'Лицевые счета',
                'Платёжные документы',
                'Дома',
              ],
              _ => <String>[],
            };
            for (final label in labels) {
              final match = find.textContaining(label);
              expect(match, findsWidgets, reason: 'Отсутствует вкладка $label');
              await tester.ensureVisible(match.first);
              await tester.pump(const Duration(milliseconds: 500));
              await tester.tap(match.first);
              for (final ms in [0, 100, 500, 3500, 100]) {
                await tester.pump(Duration(milliseconds: ms));
              }
              verify(label);
              if (screen is ActivityMonitorScreen) {
                expect(find.text(label), findsOneWidget);
                expect(
                  find.ancestor(
                    of: find.text(label),
                    matching: find.byWidgetPredicate(
                      (widget) =>
                          widget is Semantics &&
                          widget.properties.button == true &&
                          widget.properties.selected == true,
                    ),
                  ),
                  findsOneWidget,
                  reason: 'Не выбрана категория $label',
                );
                expect(
                  find.text('Петров'),
                  label == 'Стабильные' ? findsOneWidget : findsNothing,
                );
              }
              if (screen is WhatsappBroadcastScreen) {
                if (width < 520) {
                  expect(
                    find.ancestor(
                      of: match.first,
                      matching: find.byWidgetPredicate(
                        (widget) => widget is Semantics && widget.properties.selected == true,
                      ),
                    ),
                    findsOneWidget,
                    reason: 'Не выбрана вкладка $label',
                  );
                } else {
                  final control = tester.widget<IosSegmentedControl<String>>(
                    find.byType(IosSegmentedControl<String>).first,
                  );
                  expect(control.segments[control.selected], startsWith(label));
                }
              }
              if (screen is OffBalanceScreen) {
                final bar = tester.widget<ReviewFilterPillBar>(
                  find.byType(ReviewFilterPillBar).first,
                );
                expect(
                  bar.tabs.firstWhere((t) => t.keyValue == bar.activeKey).label,
                  label,
                );
              }
            }
            expect(find.byType(screen.runtimeType), findsOneWidget);
            expect(
              find.byKey(const ValueKey('offline_guard_banner')),
              findsOneWidget,
            );
            expect(
              find.textContaining('Недоступно без интернета'),
              findsNothing,
            );
            expect(find.textContaining('DioException'), findsNothing);
            expect(adapter.calls, isEmpty);
            if (complete && screen is OrganizationsScreen) {
              expect(find.text('Тестовая УК'), findsOneWidget);
            }
            if (complete) {
              expect(
                find.textContaining('Завершите синхронизацию'),
                findsNothing,
              );
              expect(
                find.textContaining('нет списка сотрудников'),
                findsNothing,
              );
            }
            if (screen is AddressCompareScreen) {
              await tester.tap(
                find.byKey(const ValueKey('local_address_compare')),
              );
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 400));
              expect(find.text('Дома на устройстве'), findsOneWidget);
            }
            if (screen is SettingsScreen &&
                width == 390 &&
                screen.standaloneCategoryId == null) {
              final subscribers = find.text('Абоненты и льготы');
              await tester.ensureVisible(subscribers.first);
              await tester.pump(const Duration(milliseconds: 400));
              await tester.tap(subscribers.first);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 650));
              expect(find.byType(SettingsCategoryScreen), findsOneWidget);
              verify('Абоненты и льготы');
            }
            if (screen is SettingsScreen &&
                screen.standaloneCategoryId == 'sync_network') {
              final action = find.text('Загрузить все данные с сервера');
              expect(action, findsOneWidget);
              await tester.ensureVisible(action);
              await tester.tap(action);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 500));
              expect(find.byType(SyncQueueScreen), findsOneWidget);
              expect(adapter.calls, isEmpty);
              if (complete) {
                final houses = await tester.runAsync(
                  () => db.select(db.savedLocations).get(),
                );
                expect(houses!.single.name, 'Мира 19');
              }
            }
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(seconds: 5));
          },
        );
      }
    }
  }
}
