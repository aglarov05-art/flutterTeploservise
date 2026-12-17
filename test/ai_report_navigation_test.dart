import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/incident_reports_screen.dart';
import 'package:teploservice_flutter/screens/reports_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/incident_report_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

const _assistant = {'format': 'report', 'question': ''};

Future<List<RequestOptions>> _open(
  WidgetTester tester,
  Widget screen, {
  Size size = const Size(320, 568),
  String firstPeriod = '2025-01-01',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final requests = <RequestOptions>[];
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final Object data;
        if (options.path == '/tariffs/billing-periods') {
          data = [
            {'period': '2025-12-01', 'is_closed': true},
            {'period': firstPeriod, 'is_closed': true},
          ];
        } else if (options.path == '/payment-documents/reports/filters') {
          data = {
            'locations': [
              {'id': 42, 'name': 'Мира 7'},
            ],
            'boiler_houses': [],
          };
        } else {
          requests.add(options);
          data = {
            'title': 'Предпросмотр',
            'assistant': ?options.data['assistant'],
            'period': 'Выбранный период',
            'metrics': {'Всего': '5'},
            'notes': [],
            'has_data': true,
            'snapshot': 'test_token',
            'unavailable': null,
            'prepared_at': '2026-12-01T10:00:00+03:00',
          };
        }
        handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        isOfflineProvider.overrideWithValue(false),
        permissionStateProvider.overrideWithBuild(
          (_, _) => const PermissionSnapshot(
            isLoaded: true,
            permissions: {'report.read': true, 'account.read': true},
          ),
        ),
        currentOrganizationFunctionProvider.overrideWithBuild(
          (_, _) => OrganizationFunction.uk,
        ),
        reportStaffProvider.overrideWithValue(const AsyncData([])),
        shiftsProvider.overrideWith(
          (_) async => [
            for (final day in [12, 11])
              ShiftInfo.fromJson({
                'shift_date': '2025-06-$day',
                'label': 'Смена $day июня',
                'total': 4,
                'is_current': day == 12,
              }),
          ],
        ),
      ],
      child: MaterialApp(home: screen),
    ),
  );
  await tester.pumpAndSettle();
  return requests;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final item = find.text(label);
  if (item.evaluate().isEmpty) await tester.scrollUntilVisible(item, 200);
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Смена, месяц и период открывают разные сводки с выбранным статусом',
    (tester) async {
      final requests = await _open(tester, const IncidentReportsScreen());
      Future<void> check(
        String button,
        String kind,
        Map<String, String> body,
      ) async {
        await _tap(tester, button);
        final request = requests.single;
        expect(request.method, 'POST');
        expect(request.path, '/ai-reports/$kind/preview');
        expect(request.data, {...body, 'assistant': _assistant});
        expect(find.text('Отправить в Pulse AI'), findsOneWidget);
        requests.clear();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await check('ИИ-отчёт за дежурство', 'shift', {
        'date_from': '2025-06-12',
      });
      await _tap(tester, 'Выбрать месяц');
      await _tap(tester, 'Текущий месяц');
      await _tap(tester, 'Активные');
      final today = DateTime.now().toUtc().add(const Duration(hours: 3));
      final start = DateTime(today.year, today.month);
      final end = DateTime(today.year, today.month + 1, 0);
      await check('ИИ-отчёт за месяц', 'month', {
        'date_from': start.toIso8601String().substring(0, 10),
        'status': 'active',
      });
      final mm = today.month.toString().padLeft(2, '0');
      await _tap(tester, '01.$mm.${today.year} — ${end.day}.$mm.${today.year}');
      final picker = find.byType(DateRangePickerDialog);
      expect(
        tester.widget<DateRangePickerDialog>(picker).initialDateRange,
        DateTimeRange(start: start, end: end),
      );
      Navigator.pop(
        tester.element(picker),
        DateTimeRange(start: DateTime(2024, 2, 29), end: DateTime(2024, 3, 5)),
      );
      await tester.pumpAndSettle();
      await check('ИИ-отчёт за период', 'period', {
        'date_from': '2024-02-29',
        'date_to': '2024-03-05',
        'status': 'active',
      });
      await check('ИИ-отчёт', 'shift', {'date_from': '2025-06-11'});
      await _tap(tester, 'ИИ-отчёт по дате смены');
      final calendar = find.byType(DatePickerDialog);
      expect(
        tester.widget<DatePickerDialog>(calendar).lastDate,
        DateTime(2025, 6, 12),
      );
      Navigator.pop(tester.element(calendar), DateTime(2024, 12, 31));
      await tester.pumpAndSettle();
      expect(requests.single.path, '/ai-reports/shift/preview');
      expect(find.text('Отправить в Pulse AI'), findsOneWidget);
      expect(requests.single.data, {
        'assistant': _assistant,
        'date_from': '2024-12-31',
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ИИ-аналитика долгов получает 12 месяцев и фильтры без адреса', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      const ReportsScreen(),
      size: const Size(320, 568),
    );
    await _tap(tester, 'Все дома');
    await _tap(tester, 'Мира 7');
    await _tap(tester, 'Исключить снятые с баланса');
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'Только снятые'),
    );
    await tester.pumpAndSettle();
    await _tap(tester, 'Диапазон');
    await _tap(tester, 'ИИ-аналитика долгов');
    expect(requests.single.path, '/ai-reports/debt/preview');
    expect(find.text('Отправить в Pulse AI'), findsOneWidget);
    expect(requests.single.data, {
      'assistant': _assistant,
      'date_from': '2025-01-01',
      'date_to': '2025-12-01',
      'location_id': 42,
      'off_balance': 'only',
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('Поддерживаются диапазон больше года и отдельный месяц', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      const ReportsScreen(),
      size: const Size(900, 600),
      firstPeriod: '2024-12-01',
    );
    await _tap(tester, 'Диапазон');
    await _tap(tester, 'ИИ-аналитика долгов');
    expect(find.text('Отправить в Pulse AI'), findsOneWidget);
    expect(requests.single.data, {
      'assistant': _assistant,
      'date_from': '2024-12-01',
      'date_to': '2025-12-01',
      'off_balance': 'exclude',
    });
    requests.clear();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, 'Один месяц');
    await _tap(tester, 'ИИ-аналитика долгов');
    expect(find.text('Отправить в Pulse AI'), findsOneWidget);
    expect(requests.single.data, {
      'assistant': _assistant,
      'date_from': '2025-12-01',
      'date_to': '2025-12-01',
      'off_balance': 'exclude',
    });
  });

  testWidgets(
    'Длинный период за пределами Pulse сохраняет режим обычного отчёта',
    (tester) async {
      final requests = await _open(
        tester,
        const ReportsScreen(),
        size: const Size(900, 600),
        firstPeriod: '2023-12-01',
      );
      await _tap(tester, 'Диапазон');
      await _tap(tester, 'ИИ-аналитика долгов');
      expect(requests.single.data, {
        'date_from': '2023-12-01',
        'date_to': '2025-12-01',
        'off_balance': 'exclude',
      });
      expect(find.text('Сформировать отчёт'), findsOneWidget);
    },
  );
}
