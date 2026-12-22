import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';
import 'package:teploservice_flutter/services/gis_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/widgets/gis_appeals_actions.dart';
import 'package:teploservice_flutter/widgets/gis_preflight_card.dart';

class _Rights extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.dataExport: true,
      PermissionKey.accountRead: true,
    },
  );
}

Map<String, dynamic> _summary(bool valid) => {
  'requisites': {
    'valid': valid,
    'errors': [if (!valid) 'Указан ОГРН банка ВТБ'],
    'warnings': ['Проверьте регион ИНН'],
  },
  'houses': {'total': 12, 'missing_fias': 2, 'missing_oktmo': 1},
  'accounts': {
    'total': 100,
    'missing_fias': 3,
    'missing_premise': 1,
    'missing_jku': 2,
    'missing_gis_number': 5,
  },
  'documents': {
    'total': 80,
    'ready': 78,
    'problems': 2,
    'with_advance': 7,
    'with_recalculation': 12,
  },
};

class _Requests {
  final calls = <RequestOptions>[];
  bool valid = false;

  GisService get service {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          calls.add(request);
          if (request.path == '/gis/preflight') {
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: request,
                data: _summary(valid),
                statusCode: 200,
              ),
            );
          } else {
            handler.reject(
              DioException.badResponse(
                statusCode: 422,
                requestOptions: request,
                response: Response<List<int>>(
                  requestOptions: request,
                  statusCode: 422,
                  data: utf8.encode('{"detail":"Уточните ОГРН организации"}'),
                ),
              ),
            );
          }
        },
      ),
    );
    return GisService(dio);
  }
}

void main() {
  test('Настройка итоговой суммы не наследуется от фильтров списка', () {
    expect(gisPdFilters(false, {'component_totals_confirmed': true, 'location_id': 3}), {'location_id': 3});
  });

  testWidgets('Подтверждение РЦ и РСО действует на проверку ПД и оба файла', (tester) async {
    tester.view.physicalSize = const Size(1200, 3100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final log = _Requests()..valid = true;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        permissionStateProvider.overrideWith(_Rights.new),
        gisServiceProvider.overrideWithValue(log.service),
        gisTemplatesProvider.overrideWith((_) async => [
          const GisTemplateInfo(kind: 'pd', title: 'ПД', available: true),
        ]),
      ],
      child: const MaterialApp(home: GisScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('gis_tab_billingPd')));
    await tester.pumpAndSettle();
    final check = find.byKey(const ValueKey('gis_component_totals'));
    expect(tester.widget<CheckboxListTile>(check).value, isFalse);
    expect(log.calls.single.queryParameters, isEmpty);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(check).value, isTrue);
    await tester.tap(find.text('Скачать список проблем'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выгрузить'));
    await tester.pumpAndSettle();
    expect(log.calls.skip(1).map((r) => r.path), [
      '/gis/preflight',
      '/gis/export/payment-documents/problems',
      '/gis/export/payment-documents',
      '/gis/preflight', // После 422 проверка автоматически обновляется.
    ]);
    for (final request in log.calls.skip(1)) {
      expect(request.queryParameters, {'component_totals_confirmed': true});
    }
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(log.calls.last.path, '/gis/preflight');
    expect(log.calls.last.queryParameters, isEmpty);
  });

  test('Пустой файл и отсутствие сводки не считаются готовой выгрузкой', () {
    GisExportResult result(int count, {bool known = true, int warnings = 0}) =>
        GisExportResult(
          bytes: Uint8List(0),
          fileName: 'gis.xlsx',
          exported: count,
          exportCountKnown: known,
          skipped: 0,
          warnings: const [],
          warningsTotal: warnings,
        );
    expect(result(0).exportNotice, contains('Не загружайте'));
    expect(result(0, known: false).exportNotice, contains('Проверьте содержимое'));
    expect(result(1, warnings: 7).hasIssues, isTrue);
    expect(result(1).hasIssues, isFalse);
  });

  test('Архив ответов загружается целиком, тома выгрузки по отдельности', () {
    expect(gisArchiveHint('appeals'), contains('ZIP целиком'));
    expect(gisArchiveHint('appeals'), contains('0.xlsx'));
    expect(gisArchiveHint('pd'), contains('Распакуйте'));
    expect(gisAnswersCancelled(false), 'Сохранение отменено.');
    expect(gisAnswersCancelled(true), contains('Только не выгруженные ранее'));
  });

  testWidgets('Квитирование требует импорт извещений и экспорт', (tester) async {
    tester.view.physicalSize = const Size(1680, 2160);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final log = _Requests()..valid = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          permissionStateProvider.overrideWith(_Rights.new),
          gisServiceProvider.overrideWithValue(log.service),
          gisTemplatesProvider.overrideWith(
            (_) async => [
              const GisTemplateInfo(
                kind: 'kvit',
                title: 'Квитирование',
                available: true,
              ),
            ],
          ),
        ],
        child: const MaterialApp(home: GisScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('gis_tab_paymentsAndKvit')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Предварительное квитирование требует'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Выгрузить'),
        matching: find.byWidgetPredicate(
          (w) => w is FilledButton && w.onPressed == null,
        ),
      ),
      findsOneWidget,
    );
  });

  test('Уникальный номер помещения заполняется из обоих форматов ЛС', () {
    const field = 'gis_premise_unique_number';
    final schema = ImportPolicySchema.fallback();
    for (final scenario in ['gis_ls', 'gis_portal']) {
      final accounts = schema
          .entitiesForScenario(scenario)
          .singleWhere((e) => e.key == 'accounts');
      expect(accounts.allFields.map((f) => f.key), contains(field));
    }
    for (final id in ['safe_fill_empty', 'gis_authoritative']) {
      expect(
        schema.presetById(id)!.policy.accounts.modeFor(field),
        FieldUpdateMode.fillEmpty,
      );
    }
  });

  test('Предпроверка и файл проблем используют один диапазон', () async {
    final log = _Requests();
    final service = log.service;
    final from = DateTime(2026, 11, 8);
    final to = DateTime(2026, 12, 30);
    await service.preflight(periodFrom: from, periodTo: to);
    await expectLater(
      service.exportPaymentDocumentsProblems(periodFrom: from, periodTo: to),
      throwsA(isA<DioException>()),
    );
    for (final request in log.calls) {
      expect(request.queryParameters, {
        'period_from': '2026-11-01',
        'period_to': '2026-12-01',
      });
      expect(request.extra[offlineNoStoreExtraKey], isTrue);
    }
  });

  testWidgets(
    'Выбор месяца обновляет проверку, список проблем доступен без ПД',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 3100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final log = _Requests();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            permissionStateProvider.overrideWith(_Rights.new),
            gisServiceProvider.overrideWithValue(log.service),
            gisTemplatesProvider.overrideWith(
              (_) async => [
                const GisTemplateInfo(kind: 'pd', title: 'ПД', available: true),
                const GisTemplateInfo(
                  kind: 'payments',
                  title: 'Внесение платы',
                  available: true,
                ),
                const GisTemplateInfo(
                  kind: 'kvit',
                  title: 'Сверка платежей',
                  available: true,
                ),
                const GisTemplateInfo(
                  kind: 'works',
                  title: 'Перечень работ',
                  available: true,
                ),
              ],
            ),
          ],
          child: const MaterialApp(home: GisScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Указан ОГРН банка ВТБ'), findsOneWidget);
      expect(find.text('Проверьте регион ИНН'), findsOneWidget);
      expect(find.text('Реквизиты организации'), findsOneWidget);
      expect(find.textContaining('Счетов без ФИАС 3'), findsOneWidget);
      expect(find.textContaining('Готово 78 из 80'), findsOneWidget);
      expect(log.calls.single.queryParameters, isEmpty);

      await tester.tap(find.text('3. Оплаты и квитирование'));
      await tester.pumpAndSettle();
      final exportButton = find.widgetWithText(FilledButton, 'Выгрузить');
      expect(exportButton, findsNWidgets(2));
      expect(
        tester.widgetList<FilledButton>(exportButton).every((b) => !b.enabled),
        isTrue,
      );
      expect(find.text('Указан ОГРН банка ВТБ'), findsOneWidget);
      await tester.tap(find.text('2. Начисления (ПД)'));
      await tester.pumpAndSettle();
      expect(find.byType(GisPreflightCard), findsOneWidget);
      expect(tester.widget<FilledButton>(exportButton).enabled, isFalse);
      await tester.tap(find.text('Все месяцы'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('month_picker_m_11')));
      await tester.pumpAndSettle();
      final month = {'period': '${DateTime.now().year}-11-01'};
      expect(log.calls.last.queryParameters, month);

      await tester.tap(find.text('Скачать список проблем'));
      await tester.pumpAndSettle();
      expect(log.calls.last.path, '/gis/export/payment-documents/problems');
      expect(log.calls.last.queryParameters, month);
      expect(
        log.calls.map((e) => e.path),
        isNot(contains('/gis/export/payment-documents')),
      );
      expect(find.text('Уточните ОГРН организации'), findsOneWidget);

      log.valid = true;
      await tester.tap(find.byTooltip('Повторить проверку'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(exportButton).enabled, isTrue);
      expect(find.text('Указан ОГРН банка ВТБ'), findsNothing);
      await tester.ensureVisible(find.text('5. Работы по домам'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('5. Работы по домам'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скачать пустой шаблон'));
      await tester.pumpAndSettle();
      expect(
        log.calls.map((e) => e.path),
        contains('/gis/templates/works/blank'),
      );
    },
  );

  testWidgets('Мобильная карточка допускает длинные подсказки и диапазоны', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 667);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: GisPreflightCard(
              selection: (
                period: null,
                from: DateTime(2026, 9),
                to: DateTime(2026, 12),
              ),
              check: AsyncData(GisPreflight.fromJson(_summary(false))),
              busy: false,
              onRefresh: () {},
              onRequisites: null,
              onProblems: () {},
              onPickMonth: () {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Сентябрь 2026 — Декабрь 2026'), findsOneWidget);
    expect(find.textContaining('Попросите администратора'), findsOneWidget);
    expect(find.textContaining('в режиме «Только пустые»'), findsOneWidget);
  });

  testWidgets('Повторная выгрузка ответов без отметки', (tester) async {
    GisAppealsExportRange? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  result = await pickGisAppealsExportRange(context),
              child: const Text('Ответы'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Ответы'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Для повторной выгрузки'), findsOneWidget);
    final toggle = find.text('Отметить ответы как выгруженные');
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final submit = find.byKey(const ValueKey('gis_export_confirm_btn'));
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(result?.onlyUnsent, isFalse);
    expect(result?.markSent, isFalse);
  });
}
