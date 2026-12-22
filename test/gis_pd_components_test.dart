import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';
import 'package:teploservice_flutter/services/gis_pd_components.dart';
import 'package:teploservice_flutter/services/gis_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/widgets/gis_payment_docs_actions.dart';
import 'package:teploservice_flutter/widgets/gis_pd_components.dart';

import 'offline/fake_adapter.dart';

const _catalog = '/api/v1/gis/pd-components/catalog';
const _check = '/api/v1/gis/preflight';
const _export = '/api/v1/gis/export/payment-documents';
const _problems = '$_export/problems';
const _file = [80, 75, 3, 4, 42, 0, 0, 128, 255];
const _entries = [
  {
    'code': '2.2',
    'name': 'Вода',
    'resources': ['hot_water'],
  },
  {
    'code': '2.3',
    'name': 'Тепловая энергия',
    'resources': ['hot_water'],
  },
  {
    'code': '4.2',
    'name': 'Пик',
    'resources': ['electricity'],
  },
  {
    'code': '4.3',
    'name': 'Ночь',
    'resources': ['electricity'],
  },
  {
    'code': '4.4',
    'name': 'Полупик',
    'resources': ['electricity'],
  },
  {'code': '6', 'name': 'Отопление', 'resources': []},
];
const _hot = {'hot_water_water': '2.2', 'hot_water_heat': '2.3'};
const _power = {'electricity_t1': '4.2', 'electricity_t2': '4.3'};
GisPdTemplate _template() =>
    GisPdTemplate('Шаблон PD-IMPv9.xlsx', Uint8List.fromList(_file));

Map<String, dynamic> _summary({required bool configured}) => {
  'requisites': {'valid': true, 'errors': [], 'warnings': []},
  'houses': {'total': 1, 'missing_fias': 0, 'missing_oktmo': 0},
  'accounts': {
    'total': 7,
    'missing_fias': 0,
    'missing_premise': 0,
    'missing_jku': 0,
    'missing_gis_number': 0,
  },
  'documents': {
    'total': 7,
    'ready': configured ? 6 : 4,
    'problems': configured ? 1 : 3,
    'component_mapping_problems': configured ? 0 : 2,
    'with_advance': 0,
    'with_recalculation': 0,
  },
};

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

void main() {
  late FakeAdapter api;
  late GisService service;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = FakeAdapter()
      ..on('POST', _catalog, (_) => const FakeReply(200, {'entries': _entries}))
      ..on('GET', _check, (_) => FakeReply(200, _summary(configured: false)))
      ..on('POST', _check, (_) => FakeReply(200, _summary(configured: true)));
    for (final path in [_export, _problems]) {
      for (final method in ['GET', 'POST']) {
        // Проверяем отправленный multipart без открытия системного диалога сохранения.
        api.on(
          method,
          path,
          (_) => const FakeReply(422, {'detail': 'Сверьте реквизиты'}),
        );
      }
    }
    final dio = fakeDio(api);
    addTearDown(dio.close);
    service = GisService(dio);
  });

  test('Только XLSX до 8 МиБ и однозначные записи НСИ 51', () {
    expect(
      () => GisPdTemplate('doc.xls', Uint8List(42)),
      throwsFormatException,
    );
    expect(() => GisPdTemplate('doc.xlsx', null), throwsFormatException);
    expect(
      () => GisPdTemplate('doc.xlsx', Uint8List(0)),
      throwsFormatException,
    );
    expect(
      () => GisPdTemplate('doc.xlsx', Uint8List(8 * 1024 * 1024 + 1)),
      throwsFormatException,
    );
    for (final invalid in [
      [],
      [null],
      [
        {'code': '2.2'},
      ],
      [..._entries, _entries.first],
    ]) {
      expect(
        () => GisPdCatalog.fromApi(_template(), invalid),
        throwsFormatException,
      );
    }
  });

  test(
    'Можно настроить одну или обе услуги, исключены неполные и повторяющиеся коды',
    () {
      final catalog = GisPdCatalog.fromApi(_template(), _entries);
      for (final valid in [
        _hot,
        _power,
        {..._hot, ..._power},
        {..._power, 'electricity_t3': '4.4'},
      ]) {
        expect(GisPdComponents.confirmed(catalog, valid).mapping, valid);
      }
      for (final invalid in <Map<String, String>>[
        {},
        {'hot_water_heat': '2.3'},
        {'hot_water_water': '2.2'},
        {'electricity_t1': '4.2'},
        {'electricity_t2': '4.3'},
        {..._hot, 'electricity_t3': '4.4'},
        {..._hot, ..._power, 'electricity_t3': '2.2'},
        {..._hot, 'electricity_t4': '4.4'},
        {..._power, 'electricity_t3': '9.9'},
      ]) {
        expect(
          () => GisPdComponents.confirmed(catalog, invalid),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'Смена организации и повторный вход сбрасывают подтверждение и файл',
    () async {
      final scope = ProviderContainer.test();
      final selected = GisPdComponents.confirmed(
        GisPdCatalog.fromApi(_template(), _entries),
        _hot,
      );
      final state = scope.read(gisPdComponentsProvider.notifier);
      state.confirm(selected);
      expect(scope.read(gisPdComponentsProvider), same(selected));
      scope.read(currentOrganizationProvider.notifier).set(42);
      expect(scope.read(gisPdComponentsProvider), isNull);
      state.confirm(selected);
      await TenantService.clear();
      expect(scope.read(gisPdComponentsProvider), isNull);
    },
  );

  test(
    'Проверка, выгрузка и проблемы используют одинаковые фильтры, исходные байты и JSON',
    () async {
      final source = Uint8List.fromList(_file);
      final template = GisPdTemplate('Шаблон.xlsx', source);
      final catalog = await service.pdComponentCatalog(template);
      source[0] = 0;
      final codes = {..._hot, ..._power, 'electricity_t3': '4.4'};
      final selected = GisPdComponents.confirmed(catalog, codes);
      final start = DateTime(2026, 1, 21), end = DateTime(2026, 5, 23);
      const filters = {
        'component_totals_confirmed': true,
        'location_id': 9,
        'search': 'Дом',
      };
      const ids = [6, 7];
      for (final settings in [null, selected]) {
        final result = await service.preflight(
          periodFrom: start,
          periodTo: end,
          accountIds: ids,
          pdFilters: filters,
          components: settings,
        );
        expect(
          result.documents.componentMappingProblems,
          settings == null ? 2 : 0,
        );
        await expectLater(
          service.exportPaymentDocuments(
            periodFrom: start,
            periodTo: end,
            accountIds: ids,
            pdFilters: filters,
            components: settings,
          ),
          throwsA(isA<DioException>()),
        );
        await expectLater(
          service.exportPaymentDocumentsProblems(
            periodFrom: start,
            periodTo: end,
            accountIds: ids,
            pdFilters: filters,
            components: settings,
          ),
          throwsA(isA<DioException>()),
        );
      }
      expect(api.requests.map((q) => q.method), [
        'POST',
        'GET',
        'GET',
        'GET',
        'POST',
        'POST',
        'POST',
      ]);
      for (final (index, req) in api.requests.indexed) {
        expect(req.extra[offlineNoStoreExtraKey], isTrue);
        if (index > 0) {
          expect(req.queryParameters, {
            ...filters,
            'period_from': '2026-01-01',
            'period_to': '2026-05-01',
            'account_ids': ids,
          });
        }
        if (req.method == 'GET') {
          expect(req.data, isNull);
          continue;
        }
        final form = req.data as FormData;
        final file = form.files.single;
        expect(file.key, 'file');
        expect(file.value.filename, 'Шаблон.xlsx');
        expect(
          await file.value.clone().finalize().expand((chunk) => chunk).toList(),
          _file,
        );
        if (index == 0) {
          expect(form.fields, isEmpty);
        } else {
          expect(form.fields.single.key, 'mapping');
          expect(jsonDecode(form.fields.single.value), codes);
        }
      }
    },
  );

  Finder key(String value) => find.byKey(ValueKey(value));
  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> mount(
    WidgetTester t,
    Widget page, {
    bool mobile = false,
    Future<GisPdTemplate?> Function()? pick,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = mobile
        ? const Size(360, 740)
        : const Size(1220, 1900);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          gisPdPickerProvider.overrideWithValue(
            pick ?? () async => _template(),
          ),
          gisServiceProvider.overrideWithValue(service),
          isOfflineProvider.overrideWithValue(false),
          permissionStateProvider.overrideWith(_Rights.new),
          gisTemplatesProvider.overrideWith(
            (_) async => [
              const GisTemplateInfo(kind: 'pd', title: 'ПД', available: true),
            ],
          ),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> configure(WidgetTester t) async {
    final save = key('gis_pd_components_save');
    bool enabled() => t.widget<FilledButton>(save).enabled;
    expect(enabled(), isFalse);
    await tap(t, key('gis_pd_template_pick'));
    expect(
      find.text('Укажите компоненты ГВС или зоны электроэнергии.'),
      findsOneWidget,
    );
    expect(enabled(), isFalse);
    await tap(t, key('gis_pd_hot_water_water'));
    expect(find.text('4.2 · Пик'), findsNothing);
    expect(find.text('6 · Отопление'), findsNothing);
    await tap(t, find.text('2.2 · Вода').last);
    expect(find.text('Для ГВС укажите оба компонента.'), findsOneWidget);
    expect(enabled(), isFalse);
    await tap(t, key('gis_pd_hot_water_heat'));
    // Доступен только текущий выбор первой строки, дубля в выпадающем меню нет.
    expect(find.text('2.2 · Вода'), findsOneWidget);
    await tap(t, find.text('2.3 · Тепловая энергия').last);
    expect(enabled(), isFalse);
    await tap(t, key('gis_pd_components_verified'));
    expect(enabled(), isTrue);
    await tap(t, save);
  }

  test(
    'Коды ограничиваются видами услуг из ответа, произвольные номера зон допустимы',
    () {
      final catalog = GisPdCatalog.fromApi(_template(), [
        ..._entries,
        {
          'code': '14',
          'name': 'Общая позиция',
          'resources': ['electricity', 'hot_water'],
        },
        {'code': '73', 'name': 'Шаблон без указания вида'},
      ]);
      expect(catalog.accepts('hot_water_water', '4.2'), isFalse);
      expect(catalog.accepts('electricity_t1', '6'), isFalse);
      expect(catalog.accepts('electricity_t3', '14'), isTrue);
      expect(catalog.accepts('hot_water_heat', '14'), isTrue);
      expect(catalog.accepts('hot_water_heat', '73'), isTrue);
      expect(
        () => GisPdComponents.confirmed(catalog, {
          ..._hot,
          'hot_water_heat': '4.2',
        }),
        throwsFormatException,
      );
      expect(
        () => GisPdComponents.confirmed(catalog, {
          'hot_water_heat': '14',
          'hot_water_water': '14',
        }),
        throwsFormatException,
      );
      const power = {'electricity_t1': '4.3', 'electricity_t2': '4.2'};
      expect(GisPdComponents.confirmed(catalog, power).mapping, power);
    },
  );

  testWidgets(
    'Файл из закрытой сессии не отправляется от имени другой организации',
    (t) async {
      final picked = Completer<GisPdTemplate?>();
      await mount(
        t,
        const Scaffold(body: GisPdComponentsControl()),
        pick: () => picked.future,
      );
      final scope = ProviderScope.containerOf(
        t.element(find.byType(GisPdComponentsControl)),
      );
      await tap(t, key('gis_pd_components'));
      await t.tap(key('gis_pd_template_pick'));
      await t.pump();
      scope.read(currentOrganizationProvider.notifier).set(110);
      picked.complete(_template());
      await t.pumpAndSettle();
      expect(find.textContaining('Сессия изменилась'), findsOneWidget);
      expect(api.requests, isEmpty);
      expect(scope.read(gisPdComponentsProvider), isNull);
    },
  );

  testWidgets(
    'Замена шаблона не переносит коды, отмена сохраняет прежнюю настройку',
    (t) async {
      await mount(t, const Scaffold(body: GisPdComponentsControl()));
      await tap(t, key('gis_pd_components'));
      await configure(t);
      await tap(t, key('gis_pd_components'));
      expect(find.text('2.2 · Вода'), findsOneWidget);
      await tap(t, key('gis_pd_template_pick'));
      expect(find.text('2.2 · Вода'), findsNothing);
      expect(
        t.widget<FilledButton>(key('gis_pd_components_save')).enabled,
        isFalse,
      );
      await tap(t, find.text('Отмена'));
      expect(find.textContaining('Подтверждено · ГВС'), findsOneWidget);
    },
  );

  testWidgets(
    'ГИС повторно проверяет шаблон после подтверждения и возвращает GET после сброса',
    (t) async {
      await mount(t, const GisScreen());
      await tap(t, key('gis_tab_billingPd'));
      expect(find.textContaining('PD_COMPONENT_MAPPING'), findsOneWidget);
      await tap(t, key('gis_component_totals'));
      await tap(t, key('gis_pd_components'));
      await configure(t);
      expect(find.textContaining('PD_COMPONENT_MAPPING'), findsNothing);
      expect(find.textContaining('Подтверждено · ГВС'), findsOneWidget);
      await tap(t, find.text('Скачать список проблем'));
      await tap(t, find.text('Выгрузить'));
      for (final path in [_check, _problems, _export]) {
        final post = api.requests.lastWhere((req) => req.uri.path == path);
        expect(post.method, 'POST');
        expect(post.queryParameters, {'component_totals_confirmed': true});
        expect(jsonDecode((post.data as FormData).fields.single.value), _hot);
      }
      await tap(t, key('gis_pd_components_reset'));
      expect(api.calls.last, 'GET $_check');
      expect(find.textContaining('PD_COMPONENT_MAPPING'), findsOneWidget);
    },
  );

  for (final problems in [true, false]) {
    testWidgets(
      'Форма выгрузки ПД повторно проверяет подтверждённый выбор, проблемы $problems',
      (t) async {
        await mount(
          t,
          Consumer(
            builder: (context, ref, _) => Scaffold(
              body: TextButton(
                onPressed: () => runGisPaymentDocsExport(
                  context,
                  ref,
                  initialPeriod: DateTime(2026, 3),
                  accountIds: [88],
                  pdFilters: {'location_id': 4},
                ),
                child: const Text('ПД'),
              ),
            ),
          ),
          mobile: true,
        );
        await tap(t, find.text('ПД'));
        expect(key('gis_pd_components'), findsOneWidget);
        await tap(t, key('gis_pd_export_confirm_btn'));
        expect(find.textContaining('PD_COMPONENT_MAPPING'), findsOneWidget);
        await tap(t, find.text('Настроить компоненты'));
        await configure(t);
        expect(find.textContaining('Готово 6 из 7'), findsOneWidget);
        await tap(
          t,
          find.text(problems ? 'Скачать файл проблем' : 'Выгрузить 6'),
        );
        expect(api.calls, [
          'GET $_check',
          'POST $_catalog',
          'POST $_check',
          'POST ${problems ? _problems : _export}',
        ]);
        for (final req in api.requests.skip(2)) {
          expect(req.queryParameters, {
            'period': '2026-03-01',
            'account_ids': [88],
            'location_id': 4,
          });
          expect(jsonDecode((req.data as FormData).fields.single.value), _hot);
        }
      },
    );
  }
}
