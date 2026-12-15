import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/services/telemetry_service.dart';
import 'package:teploservice_flutter/widgets/boiler_house/digital_twin/twin_maintenance_tab.dart';

class _Tasks extends Fake implements TelemetryService {
  final submitted = <(String, String, int?, int?)>[];

  @override
  Future<MaintenanceTaskModel> createMaintenanceTask(
    int boilerHouseId, {
    int? equipmentUnitId,
    int? componentId,
    required String taskType,
    required String title,
    int? intervalHours,
    int? intervalDays,
    int? dueAtHours,
    DateTime? dueAtDate,
    String? notes,
  }) async {
    submitted.add((taskType, title, intervalDays, intervalHours));
    return MaintenanceTaskModel(
      id: 1,
      boilerHouseId: boilerHouseId,
      taskType: taskType,
      title: title,
      createdAt: DateTime.utc(2026, 12, 15),
    );
  }
}

void main() {
  final now = DateTime.utc(2026, 12, 13);
  final overview = BoilerHouseMaintenanceOverviewModel(
    boilerHouseId: 42,
    overdueCount: 1,
    dueSoonCount: 1,
    scheduledCount: 1,
    verificationsOverdueCount: 1,
    verificationsDue30dCount: 2,
    tasks: [
      MaintenanceTaskModel(
        id: 1,
        boilerHouseId: 42,
        equipmentUnitId: 10,
        componentId: 22,
        taskType: 'verification',
        title: 'Поверка манометра',
        currentOperatingHours: 1460,
        createdAt: now,
        status: 'overdue',
      ),
      MaintenanceTaskModel(
        id: 2,
        boilerHouseId: 42,
        taskType: 'to_hours',
        title: 'ТО горелки',
        createdAt: now,
        status: 'due_soon',
      ),
      MaintenanceTaskModel(
        id: 3,
        boilerHouseId: 42,
        taskType: 'to_calendar',
        title: 'Промывка',
        createdAt: now,
      ),
    ],
    verificationsDue: [
      for (final entry in {22: -3, 23: 13, 24: 14}.entries)
        VerificationDueModel(
          componentId: entry.key,
          boilerHouseId: 42,
          slotName: 'Прибор №${entry.key}',
          category: 'instrumentation',
          nextVerificationAt: now.add(Duration(days: entry.value)),
          daysLeft: entry.value,
          isOverdue: entry.value < 0,
        ),
    ],
  );

  Future<void> showTab(
    WidgetTester tester,
    Size size, {
    _Tasks? tasks,
    BoilerHouseMaintenanceOverviewModel? data,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (tasks != null) telemetryServiceProvider.overrideWithValue(tasks),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TwinMaintenanceTab(
                boilerHouseId: 42,
                canWrite: true,
                initialOverview: data ?? overview,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openForm(
    WidgetTester t,
    _Tasks tasks, {
    bool withUnit = false,
  }) async {
    await showTab(
      t,
      const Size(375, 812),
      tasks: tasks,
      data: BoilerHouseMaintenanceOverviewModel(
        boilerHouseId: 42,
        unitProgress: [
          if (withUnit)
            const MaintenanceUnitProgressModel(
              unitId: 1,
              unitName: 'Агрегат',
              unitType: 'boiler',
            ),
        ],
      ),
    );
    await t.tap(find.byKey(const ValueKey('maint_add_task_btn')));
    await t.pumpAndSettle();
  }

  Finder input(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText?.startsWith(label) == true,
  );

  Future<void> enter(WidgetTester t, String label, String value) async {
    await t.enterText(input(label), value);
    await t.pumpAndSettle();
  }

  Future<void> submit(WidgetTester t) async {
    await t.tap(find.text('Создать'));
    await t.pumpAndSettle();
  }

  const titleError = 'Укажите название регламентной работы (минимум 2 символа)';
  const daysError = 'Укажите периодичность от 1 до 3650 дней';
  const hoursError = 'Укажите интервал от 1 до 100 000 моточасов';

  testWidgets(
    'Календарь — 0 дней, затем 30. Ошибка снимается до повторной отправки',
    (t) async {
      final tasks = _Tasks();
      await openForm(t, tasks);
      await t.tap(find.text('Календарь'));
      await t.pumpAndSettle();
      await submit(t);
      expect(find.text(titleError), findsOneWidget);
      await enter(t, 'Название работы', 'Тест');
      expect(find.text(titleError), findsNothing);
      await enter(t, 'Периодичность', '0');
      await submit(t);
      expect(find.text(daysError), findsOneWidget);
      await enter(t, 'Периодичность', '30');
      expect(find.text(daysError), findsNothing);
      expect(tasks.submitted, isEmpty);
      await submit(t);
      expect(tasks.submitted, [('to_calendar', 'Тест', 30, null)]);
    },
  );

  testWidgets(
    'Название из одной буквы не проходит проверку, правка имени не скрывает ошибку дней',
    (t) async {
      final tasks = _Tasks();
      await openForm(t, tasks);
      await t.tap(find.text('Календарь'));
      await t.pumpAndSettle();
      await enter(t, 'Периодичность', '0');
      expect(find.text(titleError), findsNothing);
      expect(find.text(daysError), findsNothing);
      await submit(t);
      await enter(t, 'Название работы', ' Я ');
      expect(find.text(titleError), findsOneWidget);
      await enter(t, 'Периодичность', '3651');
      expect(find.text(titleError), findsOneWidget);
      await enter(t, 'Название работы', 'ТО');
      expect(find.text(titleError), findsNothing);
      expect(find.text(daysError), findsOneWidget);
      await enter(t, 'Название работы', 'ТО 2');
      expect(find.text(daysError), findsOneWidget);
      await enter(t, 'Периодичность', '3650');
      expect(find.text(daysError), findsNothing);
      await enter(t, 'Периодичность', '');
      expect(find.text(daysError), findsOneWidget);
      await enter(t, 'Периодичность', '1');
      expect(find.text(daysError), findsNothing);
      expect(tasks.submitted, isEmpty);
    },
  );

  testWidgets(
    'Ошибка интервала моточасов снимается при исправлении и не переносится в календарь',
    (t) async {
      final tasks = _Tasks();
      await openForm(t, tasks, withUnit: true);
      await enter(t, 'Название работы', 'Тест');
      await enter(t, 'Интервал наработки', '100001');
      await submit(t);
      expect(find.text(hoursError), findsOneWidget);
      await enter(t, 'Интервал наработки', '100000');
      expect(find.text(hoursError), findsNothing);
      await enter(t, 'Интервал наработки', '0');
      expect(find.text(hoursError), findsOneWidget);
      await t.tap(find.text('Календарь'));
      await t.pumpAndSettle();
      expect(find.text(hoursError), findsNothing);
      await t.tap(find.text('Моточасы'));
      await t.pumpAndSettle();
      expect(find.text(hoursError), findsOneWidget);
      expect(tasks.submitted, isEmpty);
    },
  );

  for (final size in [const Size(375, 812), const Size(1440, 900)]) {
    testWidgets('Реестр и график поверки не дублируют друг друга $size', (
      tester,
    ) async {
      await showTab(tester, size);
      for (final entry in {
        'overdue': 1,
        'due_soon': 2,
        'scheduled': 2,
      }.entries) {
        final card = find.byKey(ValueKey('maint_cnt_${entry.key}'));
        expect(
          find.descendant(of: card, matching: find.text('${entry.value}')),
          findsOneWidget,
        );
      }
      await tester.tap(find.byKey(const ValueKey('maint_cnt_due_soon')));
      await tester.pumpAndSettle();
      expect(find.text('ТО горелки'), findsOneWidget);
      expect(find.text('Прибор №23'), findsOneWidget);
      expect(find.text('Прибор №24'), findsNothing);
      expect(find.text('Промывка'), findsNothing);
      expect(find.text('Поверка манометра'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('maint_cnt_scheduled')));
      await tester.pumpAndSettle();
      expect(find.text('Прибор №24'), findsOneWidget);
      expect(find.text('Промывка'), findsOneWidget);
      expect(find.text('ТО горелки'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'ТО по моточасам требует агрегат, счётчик сохраняется без ручной правки',
    (tester) async {
      await showTab(tester, const Size(375, 812));
      final complete = find.byKey(const ValueKey('maint_complete_btn_1'));
      await tester.ensureVisible(complete);
      await tester.tap(complete);
      await tester.pumpAndSettle();
      final fields = tester.widgetList<TextField>(find.byType(TextField));
      final hours = fields.singleWhere(
        (field) => field.decoration?.hintText == '1460',
      );
      expect(hours.controller?.text, isEmpty);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      final create = find.byKey(const ValueKey('maint_add_task_btn'));
      await tester.ensureVisible(create);
      await tester.tap(create);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).first,
        'Работа по наработке',
      );
      await tester.tap(find.text('Создать'));
      await tester.pumpAndSettle();
      expect(find.text('Для учёта моточасов выберите агрегат'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
