import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/screens/incident_reports_screen.dart';
import 'package:teploservice_flutter/services/incident_report_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

void main() {
  for (final (counts, incident, failure, house, active) in [
    ((1, 0, 0, 0), 'инцидент', 'аварий', 'домов', 'не закрыто'),
    ((0, 0, 0, 0), 'инцидентов', 'аварий', 'домов', 'не закрыто'),
    ((1, 1, 1, 1), 'инцидент', 'авария', 'дом', 'не закрыт'),
    ((2, 2, 2, 2), 'инцидента', 'аварии', 'дома', 'не закрыты'),
    ((5, 5, 5, 5), 'инцидентов', 'аварий', 'домов', 'не закрыто'),
    ((11, 11, 11, 11), 'инцидентов', 'аварий', 'домов', 'не закрыто'),
    ((21, 21, 21, 21), 'инцидент', 'авария', 'дом', 'не закрыт'),
  ]) {
    testWidgets('Текущее дежурство — склонение четырёх подписей при $counts', (
      tester,
    ) async {
      final (total, failures, houses, open) = counts;
      final shift = ShiftInfo(
        shiftDate: '2026-12-15',
        label: 'Текущая смена',
        isCurrent: true,
        total: total,
        boilerFailures: failures,
        housesAffected: houses,
        stillActive: open,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentOrganizationFunctionProvider.overrideWithBuild(
              (_, _) => OrganizationFunction.rso,
            ),
            permissionStateProvider.overrideWithBuild(
              (_, _) => const PermissionSnapshot(isLoaded: true),
            ),
            shiftsProvider.overrideWith((_) async => [shift]),
            reportStaffProvider.overrideWithValue(const AsyncData([])),
          ],
          child: const MaterialApp(home: IncidentReportsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      for (final (count, label) in [
        (total, incident),
        (failures, failure),
        (houses, house),
        (open, active),
      ]) {
        final row = find.ancestor(
          of: find.text(label),
          matching: find.byType(Row),
        );
        expect(
          find.descendant(of: row, matching: find.text('$count')),
          findsOneWidget,
        );
      }
    });
  }
}
