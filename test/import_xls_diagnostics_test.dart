import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/import_center/import_center_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';

class _FixedPermissions extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _FixedPermissions(this._snap);
  @override
  PermissionSnapshot build() => _snap;
}

class _DiagAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final Map<String, dynamic Function(RequestOptions)> _handlers = {};

  void on(String method, String path, dynamic Function(RequestOptions) fn) {
    _handlers['${method.toUpperCase()} $path'] = fn;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      await requestStream.drain<void>();
    }
    final fn = _handlers['${options.method.toUpperCase()} ${options.path}'];
    final payload = fn != null ? fn(options) : <String, dynamic>{};
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(payload)),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Widget _wrapApp(_DiagAdapter adapter, Widget child) {
  final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v1'));
  dio.httpClientAdapter = adapter;
  return ProviderScope(
    overrides: [
      dioProvider.overrideWithValue(dio),
      permissionStateProvider.overrideWith(
        () => _FixedPermissions(
          const PermissionSnapshot(
            isLoaded: true,
            isAdmin: true,
            permissions: {
              PermissionKey.dataImport: true,
              PermissionKey.accountImport: true,
              PermissionKey.accountCreate: true,
              PermissionKey.accountDelete: true,
            },
          ),
        ),
      ),
    ],
    child: MaterialApp(theme: AppTheme.darkTheme, home: child),
  );
}

void _setupBaseHandlers(_DiagAdapter adapter) {
  adapter.on('GET', '/boiler-houses/', (_) => [
        {'id': 1, 'address': 'ООО УК «Стандарт-Сервис»'},
      ]);
  adapter.on('GET', '/import/policy-schema', (_) => <String, dynamic>{});
  adapter.on('GET', '/import/status-overview', (_) => {
        'boiler_houses_total': 1,
        'houses_total': 14,
        'houses_with_fias': 14,
        'accounts_total': 219,
        'accounts_with_gis_els': 219,
        'payment_documents_total': 0,
      });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Filename period parsers (Bug #5)', () {
    test('tryParseBaosnaPeriodFromFilename parses MMYY and ignores invalid', () {
      expect(
        tryParseBaosnaPeriodFromFilename('baosna0325.XLS'),
        DateTime(2025, 3, 1),
      );
      expect(
        tryParseBaosnaPeriodFromFilename('/tmp/dir/baosna_1126.xls'),
        DateTime(2026, 11, 1),
      );
      expect(
        tryParseBaosnaPeriodFromFilename('C:\\gis\\baosna-0726.xlsx'),
        DateTime(2026, 7, 1),
      );
      expect(tryParseBaosnaPeriodFromFilename('baosna1326.XLS'), isNull);
      expect(tryParseBaosnaPeriodFromFilename('baosna.xlsx'), isNull);
      expect(tryParseBaosnaPeriodFromFilename(null), isNull);
    });

    test('tryParseBd9MonthFromFilename parses 01..12 and ignores -1/-2/-3 browser suffixes', () {
      expect(tryParseBd9MonthFromFilename('BD9GISTO10.Xls'), 10);
      expect(tryParseBd9MonthFromFilename('BD9GISTO03.Xls'), 3);
      expect(tryParseBd9MonthFromFilename('2BD9GISTOODN_11.xlsx'), 11);
      // Суффиксы копий браузера НЕ должны давать ложное срабатывание!
      expect(tryParseBd9MonthFromFilename('BD9GISTO-1.Xls'), isNull);
      expect(tryParseBd9MonthFromFilename('BD9GISTO-2.Xls'), isNull);
      expect(tryParseBd9MonthFromFilename('BD9GISTO-3.Xls'), isNull);
      expect(tryParseBd9MonthFromFilename('BD9GISTO.Xls'), isNull);
      expect(tryParseBd9MonthFromFilename('BD9GISTO13.Xls'), isNull);
    });

    test('XlsDiagnosticsSummary parses critical/warning/info items from response', () {
      final result = ImportExecutionResult.fromJson({
        'status': 'success',
        'dry_run': true,
        'statistics': {'payment_docs_created': 218, 'payment_docs_updated': 0},
        'diagnostics': {
          'has_critical_warnings': true,
          'critical_count': 1,
          'warning_count': 1,
          'info_count': 1,
          'items': [
            {
              'code': 'BD9_PAYMENT_DATES_WRONG_MONTH',
              'severity': 'critical',
              'title': 'Даты оплат из другого месяца',
              'message': '33 из 33 платежей датированы 2026-10.',
            },
            {
              'code': 'CROSS_MONTH_BALANCE_JUMPS',
              'severity': 'warning',
              'title': 'Скачки сальдо',
              'message': '131 ЛС (+61 422.40 ₽).',
            },
            {
              'code': 'BD9_FOXPRO_ROUNDING',
              'severity': 'info',
              'title': 'Округление FoxPro',
              'message': '1 округление в допуске.',
            },
          ],
        },
      });

      expect(result.hasCriticalDiagnostics, isTrue);
      expect(result.xlsDiagnostics, isNotNull);
      expect(result.xlsDiagnostics!.items.length, 3);
      expect(result.xlsDiagnostics!.criticalItems.single.code,
          'BD9_PAYMENT_DATES_WRONG_MONTH');
    });
  });

  group('ImportCenterScreen XLS auto-period & diagnostics UI', () {
    testWidgets(
        'Auto-detects period from baosna0726.XLS, shows mismatch banner for BD9GISTO10.Xls, and displays diagnostics card',
        (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final adapter = _DiagAdapter();
      _setupBaseHandlers(adapter);

      adapter.on('POST', '/import/xls', (opts) {
        final fd = opts.data as FormData;
        final isDry = fd.fields.any((e) => e.key == 'dry_run' && e.value == 'true');
        return {
          'status': 'success',
          'dry_run': isDry,
          'statistics': {'payment_docs_created': 218, 'payment_docs_updated': 0},
          'diagnostics': {
            'has_critical_warnings': true,
            'critical_count': 1,
            'warning_count': 1,
            'info_count': 0,
            'items': [
              {
                'code': 'BD9_PAYMENT_DATES_WRONG_MONTH',
                'severity': 'critical',
                'title': 'Даты оплат в файле относятся к другому месяцу',
                'message': '33 из 33 платежей датированы 2026-10, выбран период 07.2026.',
              },
              {
                'code': 'CROSS_MONTH_BALANCE_JUMPS',
                'severity': 'warning',
                'title': 'Скачки входящего сальдо',
                'message': 'У 3 ЛС сальдо отличается от прошлого месяца.',
              },
            ],
          },
          'warnings': [],
        };
      });

      await tester.pumpWidget(
        _wrapApp(
          adapter,
          ImportCenterScreen(
            initialScenario: ImportScenario.billingXls,
            initialFiles: [
              UploadFile(
                name: 'baosna0726.XLS',
                bytes: Uint8List.fromList([1, 2, 3]),
              ),
            ],
            initialXlsFile2: UploadFile(
              name: 'BD9GISTO10.Xls',
              bytes: Uint8List.fromList([4, 5, 6]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Период автоподставился из baosna0726.XLS -> Июль 2026 + бейдж «Авто из файла».
      expect(
        find.byKey(const ValueKey('xls_period_auto_badge')),
        findsOneWidget,
      );
      expect(find.textContaining('Июль 2026'), findsWidgets);

      // 2) Inline-баннер предупреждает о несовпадении BD9GISTO10.Xls (месяц 10 vs 07.2026).
      expect(
        find.byKey(const ValueKey('xls_period_mismatch_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('xls_apply_detected_period_btn')),
        findsOneWidget,
      );

      // 3) Кнопка «Применить загрузку» БЕЗ предварительного Dry-Run сама запускает
      //    preflight dry-run, показывает карточку «Автопроверка XLS» и диалог с красным блоком!
      final applyBtn = find.byKey(const ValueKey('import_center_apply_btn'));
      await tester.ensureVisible(applyBtn);
      await tester.tap(applyBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('import_apply_confirm_dialog')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('confirm_xls_critical_diagnostics')),
        findsOneWidget,
      );
      expect(find.text('Всё равно применить'), findsOneWidget);

      // Отменяем запись — в базу ушёл ТОЛЬКО preflight dry_run=true!
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();

      final xlsPosts =
          adapter.requests.where((r) => r.path == '/import/xls').toList();
      expect(xlsPosts.length, 1);
      final fd0 = xlsPosts.single.data as FormData;
      expect(
        fd0.fields.any((e) => e.key == 'dry_run' && e.value == 'true'),
        isTrue,
      );
      expect(
        fd0.fields.any((e) => e.key == 'period_date' && e.value == '2026-07-01'),
        isTrue,
      );

      // Карточка «Автопроверка XLS» видна на экране с критическим и warning-пунктами.
      expect(
        find.byKey(const ValueKey('xls_diagnostics_card')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('xls_diag_item_BD9_PAYMENT_DATES_WRONG_MONTH')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('xls_diag_item_CROSS_MONTH_BALANCE_JUMPS')),
        findsOneWidget,
      );
    });

    testWidgets(
        '1-click fix button aligns selected period to baosna filename and clears mismatch banner',
        (tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final adapter = _DiagAdapter();
      _setupBaseHandlers(adapter);

      await tester.pumpWidget(
        _wrapApp(
          adapter,
          ImportCenterScreen(
            initialScenario: ImportScenario.billingXls,
            initialPeriod: DateTime(2026, 11, 1),
            initialFiles: [
              UploadFile(
                name: 'baosna1026.XLS',
                bytes: Uint8List.fromList([1, 2, 3]),
              ),
            ],
            initialXlsFile2: UploadFile(
              name: 'BD9GISTO10.Xls',
              bytes: Uint8List.fromList([4, 5, 6]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Период 11.2026 не совпадает с baosna1026.XLS и BD9GISTO10.Xls -> баннер виден.
      expect(
        find.byKey(const ValueKey('xls_period_mismatch_banner')),
        findsOneWidget,
      );

      // Жмём 1-клик кнопку «Выставить Октябрь 2026» -> период выравнивается и баннер исчезает!
      final fixBtn = find.byKey(const ValueKey('xls_apply_detected_period_btn'));
      await tester.ensureVisible(fixBtn);
      await tester.tap(fixBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('xls_period_mismatch_banner')),
        findsNothing,
      );
      expect(find.textContaining('Октябрь 2026'), findsWidgets);
    });

    testWidgets(
        'Changing tariff parameter after Dry-Run invalidates cached preview and runs fresh preflight before Apply',
        (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final adapter = _DiagAdapter();
      _setupBaseHandlers(adapter);

      adapter.on('POST', '/import/xls', (opts) {
        final fd = opts.data as FormData;
        final isDry =
            fd.fields.any((e) => e.key == 'dry_run' && e.value == 'true');
        return {
          'status': 'success',
          'dry_run': isDry,
          'statistics': {'payment_docs_created': 10, 'payment_docs_updated': 0},
          'diagnostics': {
            'has_critical_warnings': false,
            'critical_count': 0,
            'warning_count': 0,
            'info_count': 0,
            'items': const [],
          },
          'warnings': const [],
        };
      });

      await tester.pumpWidget(
        _wrapApp(
          adapter,
          ImportCenterScreen(
            initialScenario: ImportScenario.billingXls,
            initialFiles: [
              UploadFile(
                name: 'baosna1026.XLS',
                bytes: Uint8List.fromList([1, 2, 3]),
              ),
            ],
            initialXlsFile2: UploadFile(
              name: 'BD9GISTO10.Xls',
              bytes: Uint8List.fromList([4, 5, 6]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Запускаем Dry-Run -> карточка результата появляется.
      final dryBtn = find.byKey(const ValueKey('import_center_dry_run_btn'));
      await tester.ensureVisible(dryBtn);
      await tester.tap(dryBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('import_result_card')), findsOneWidget);

      // 2) Меняем параметр тарифа -> кэшированный результат Dry-Run обязан сброситься!
      final dd = find.byKey(const ValueKey('xls_tariff_service_dropdown'));
      await tester.ensureVisible(dd);
      await tester.tap(dd);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Техобслуживание').last);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('import_result_card')), findsNothing);

      // 3) Жмём Apply -> перед записью обязан уйти свежий preflight dry_run=true с tariff_service=maintenance!
      final applyBtn = find.byKey(const ValueKey('import_center_apply_btn'));
      await tester.ensureVisible(applyBtn);
      await tester.tap(applyBtn);
      await tester.pumpAndSettle();

      // Подтверждаем Apply (если диалог открылся — т.к. у billing_safe есть overwrite на payment_documents).
      final confirmBtn = find.byKey(const ValueKey('import_apply_confirm_btn'));
      if (confirmBtn.evaluate().isNotEmpty) {
        await tester.tap(confirmBtn);
        await tester.pumpAndSettle();
      }

      final xlsPosts =
          adapter.requests.where((r) => r.path == '/import/xls').toList();
      // 1) первый Dry-Run (auto), 2) свежий preflight Dry-Run (maintenance), 3) Apply (maintenance)
      expect(xlsPosts.length, 3);
      final preflightFd = xlsPosts[1].data as FormData;
      expect(
        preflightFd.fields.any((e) => e.key == 'dry_run' && e.value == 'true'),
        isTrue,
      );
      expect(
        preflightFd.fields
            .any((e) => e.key == 'tariff_service' && e.value == 'maintenance'),
        isTrue,
      );
      final applyFd = xlsPosts[2].data as FormData;
      expect(
        applyFd.fields.any((e) => e.key == 'dry_run' && e.value == 'false'),
        isTrue,
      );
      expect(
        applyFd.fields
            .any((e) => e.key == 'tariff_service' && e.value == 'maintenance'),
        isTrue,
      );
    });
  });
}
