import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/screens/incident_reports_screen.dart';
import 'package:teploservice_flutter/services/incident_report_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

class _Reports extends Fake implements IncidentReportService {
  final requests = <String>[];

  @override
  Future<ReportSummary> shiftSummary({
    String? shiftDate,
    bool compact = false,
  }) async {
    requests.add('shift ${shiftDate ?? "current"}');
    return ReportSummary.fromJson({
      'title': 'Сводка смены',
      'period_label': '15 декабря 2026 — 16 декабря 2026',
    });
  }

  @override
  Future<ReportSummary> periodSummary({
    required DateTime from,
    required DateTime to,
    int? boilerHouseId,
    int? houseId,
    String? status,
  }) async {
    requests.add('period');
    return ReportSummary.fromJson({
      'title': 'Сводка периода',
      'period_label': 'Неделя',
    });
  }
}

void main() {
  testWidgets('Выбранный период не подменяет текущую или прошлую смену', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final reports = _Reports();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentOrganizationFunctionProvider.overrideWithBuild(
            (_, _) => OrganizationFunction.uk,
          ),
          incidentReportServiceProvider.overrideWithValue(reports),
          shiftsProvider.overrideWith(
            (_) async => const [
              ShiftInfo(
                shiftDate: '2026-12-15',
                label: 'Текущая смена',
                isCurrent: true,
                total: 10,
                boilerFailures: 0,
                housesAffected: 4,
                stillActive: 10,
              ),
              ShiftInfo(
                shiftDate: '2026-12-14',
                label: 'Вчерашняя смена',
                isCurrent: false,
                total: 4,
                boilerFailures: 0,
                housesAffected: 2,
                stillActive: 1,
              ),
            ],
          ),
          reportStaffProvider.overrideWithValue(const AsyncData([])),
        ],
        child: const MaterialApp(home: IncidentReportsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tapText(String label) async {
      final item = find.text(label);
      // Прошлые смены ниже выбора месяца и периода. На небольшом экране
      // ListView создаёт их карточки только при прокрутке.
      if (item.evaluate().isEmpty) {
        await tester.scrollUntilVisible(item, 200);
      }
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      await tester.tap(item);
      // Пока предпросмотр открыт, в фоне анимирован индикатор загрузки.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
    }

    await tapText('Выбрать период');
    await tapText('Выбрать');
    for (final (button, request, title) in [
      ('Посмотреть', 'period', 'Сводка периода'),
      ('Отчёт за дежурство', 'shift current', 'Сводка смены'),
      ('Вчерашняя смена', 'shift 2026-12-14', 'Сводка смены'),
    ]) {
      await tapText(button);
      expect(reports.requests.last, request);
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
    }
    expect(reports.requests, ['period', 'shift current', 'shift 2026-12-14']);
    expect(tester.takeException(), isNull);
  });
}
