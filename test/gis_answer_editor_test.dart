import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/widgets/incident_detail/gis_appeal_card.dart';

const _person = GisExecutor(
  id: 8,
  gisGuid: 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
  fullName: 'Учебная Александра Владимировна',
  position: 'Ведущий специалист по обращениям жителей',
  email: 'training@example.org',
);
const _previous = 'Ранее сохранённый ответ';
const _error = 'Введённые данные не приняты. Проверьте исполнителя.';
final _long = List.filled(
  90,
  'В учебном доме проверены обращения жильцов.',
).join('\n');

IncidentResponse _snapshot({
  String? text = _previous,
  String status = 'В работе',
  bool? done = true,
  bool? auto = true,
}) => IncidentResponse(
  id: 42,
  updatedAt: '2026-12-15T12:00:00Z',
  gisAppealGuid: 'example',
  gisAppealStatus: status,
  gisAnswerText: text,
  gisAnswerExecutorName: _person.fullName,
  gisAnswerExecutorGuid: _person.gisGuid,
  gisAnswerMarkDone: done,
  gisAnswerAutoSend: auto,
);

class _Api extends Fake implements IncidentService {
  final writes = <IncidentUpdate>[];
  bool fail = false;
  bool staleAnswer = false;
  Completer<void>? delay;
  String status = 'В работе';
  @override
  Future<IncidentResponse> updateIncident(
    int id,
    IncidentUpdate update, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) async {
    writes.add(update);
    if (delay != null) await delay!.future;
    if (fail) {
      final options = RequestOptions(path: '/incidents/42');
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: options,
          statusCode: 422,
          data: {'detail': _error},
        ),
      );
    }
    return _snapshot(
      text: staleAnswer ? _previous : update.gisAnswerText,
      status: status,
      done: update.gisAnswerMarkDone,
      auto: update.gisAnswerAutoSend,
    );
  }
}

class _Journal extends Fake implements SyncRepository {
  final writes = <(IncidentUpdate, String?)>[];
  @override
  Future<void> updateIncidentOffline(
    IncidentUpdate update, {
    bool resume = false,
    String? baseVersion,
  }) async {
    writes.add((update, baseVersion));
  }
}

Future<_Api> _open(
  WidgetTester t, {
  Size size = const Size(320, 568),
  bool offline = false,
  SyncRepository? journal,
  String status = 'В работе',
  String? text = _previous,
  bool canEdit = true,
  bool directoryError = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final nav = GlobalKey<NavigatorState>();
  final api = _Api()..status = status;
  final bus = RealtimeEventBus();
  addTearDown(bus.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        incidentServiceProvider.overrideWithValue(api),
        realtimeEventBusProvider.overrideWithValue(bus),
        isOfflineProvider.overrideWithValue(offline),
        canEditOfflineProvider.overrideWithValue(journal != null),
        if (journal != null) syncRepositoryProvider.overrideWithValue(journal),
        permissionStateProvider.overrideWithBuild(
          (_, _) => PermissionSnapshot(
            isLoaded: true,
            permissions: {
              PermissionKey.incidentRead: true,
              PermissionKey.incidentUpdate: canEdit,
            },
          ),
        ),
        gisExecutorsProvider.overrideWith((_) async {
          if (directoryError) throw StateError('Ошибка учебного справочника');
          return [_person];
        }),
      ],
      child: MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('Список')),
      ),
    ),
  );
  nav.currentState!.push(
    MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: GisAppealCard(
            incident: _snapshot(status: status, text: text),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return api;
}

Finder get _answer => find.byType(TextField);
Finder get _save => find.widgetWithText(FilledButton, 'Сохранить ответ');
String _value(WidgetTester t) => t.widget<TextField>(_answer).controller!.text;

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> _type(WidgetTester t, String value) async {
  await t.ensureVisible(_answer);
  await t.pumpAndSettle();
  await t.enterText(_answer, value);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('Текст по отозванному обращению не меняет исполнение и отправку', (t) async {
    final api = await _open(t, status: 'Отозвано');
    expect(find.text('Отметить обращение исполненным'), findsNothing);
    expect(find.text('Отправить ответ заявителю автоматически'), findsNothing);
    await _type(t, 'Проверили адрес');
    await _tap(t, _save);
    final patch = api.writes.single.toJson();
    expect(patch['gis_answer_text'], 'Проверили адрес');
    expect(patch.containsKey('gis_answer_mark_done'), isFalse);
    expect(patch.containsKey('gis_answer_auto_send'), isFalse);
    expect(patch.containsKey('status'), isFalse);
    expect(find.textContaining('Текущий статус обращения не допускает выгрузку'), findsOneWidget);
  });

  testWidgets('Ответ и выбранный исполнитель записываются до отправки', (t) async {
    final journal = _Journal();
    final api = await _open(t, journal: journal);
    await _type(t, 'Проверили адрес');
    await _tap(t, _save);
    expect(api.writes, isEmpty);
    final (answer, version) = journal.writes.single;
    expect(answer.gisAnswerText, 'Проверили адрес');
    expect(answer.gisAnswerExecutorGuid, _person.gisGuid);
    expect(version, _snapshot().updatedAt);
    expect(t.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(568, 300)]) {
    testWidgets('Длинный ответ и исполнитель полностью читаются на $size', (
      t,
    ) async {
      final api = await _open(t, size: size);
      await _type(t, _long);
      expect(_value(t), _long);
      if (size.height == 300) expect(t.getSize(_answer).height, lessThan(210));
      for (final label in [
        _person.fullName,
        _person.subtitle,
        'Сохранить ответ',
      ]) {
        final field = find.text(label);
        await t.ensureVisible(field);
        await t.pumpAndSettle();
        final paragraph = t.renderObject<RenderParagraph>(field);
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: label.length),
        );
        expect(
          boxes.last.bottom,
          lessThanOrEqualTo(paragraph.size.height + 0.1),
          reason: label,
        );
      }
      await _tap(t, _save);
      expect(api.writes.single.gisAnswerText, _long);
      expect(api.writes.single.gisAnswerExecutorGuid, _person.gisGuid);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'Назад сохраняет черновик при отмене, явный выход не пишет на $size',
      (t) async {
        final api = await _open(t, size: size);
        await _type(t, _long);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await _tap(t, find.text('Продолжить правку'));
        expect(_value(t), _long);
        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
        await _tap(t, find.text('Выйти без сохранения'));
        expect(find.text('Список'), findsOneWidget);
        expect(api.writes, isEmpty);
      },
    );
  }

  testWidgets('Пробелы не стирают сохранённый ответ без подтверждения', (
    t,
  ) async {
    final api = await _open(t);
    await _type(t, '   ');
    await _tap(t, _save);
    expect(api.writes, isEmpty);
    await _tap(t, find.text('Отмена'));
    expect(api.writes, isEmpty);
    await _tap(t, _save);
    await _tap(t, find.text('Очистить ответ'));
    expect(api.writes.single.gisAnswerText, '');
    expect(find.textContaining('Ответ очищен'), findsOneWidget);
  });

  testWidgets(
    'На ожидании повтор и выход заблокированы, после отказа возможен ручной повтор',
    (t) async {
      final api = await _open(t);
      api.delay = Completer<void>();
      api.fail = true;
      await _type(t, _long);
      await t.ensureVisible(_save);
      await t.pumpAndSettle();
      await t.tap(_save);
      await t.pump();
      await t.binding.handlePopRoute();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.byType(GisAppealCard), findsOneWidget);
      expect(t.widget<TextField>(_answer).readOnly, isTrue);
      expect(api.writes, hasLength(1));
      api.delay!.complete();
      await t.pumpAndSettle();
      expect(_value(t), _long);
      await t.pump(const Duration(seconds: 8));
      await t.pumpAndSettle();
      expect(find.textContaining(_error), findsOneWidget);
      api.fail = false;
      await _tap(t, _save);
      expect(api.writes, hasLength(2));
      expect(find.textContaining(_error), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Список'), findsOneWidget);
    },
  );

  testWidgets(
    'Вне сети выбор и текст остаются в форме, без попытки отправить',
    (t) async {
      final api = await _open(t, offline: true);
      await _type(t, 'Учебный текст');
      expect(t.widget<FilledButton>(_save).onPressed, isNull);
      expect(find.textContaining('Нет сети'), findsOneWidget);
      expect(api.writes, isEmpty);
    },
  );

  testWidgets(
    'Статус не допускает выгрузку — текст сохранён без обещания отправки',
    (t) async {
      final api = await _open(t, status: 'Новое');
      await _type(t, 'Учебный текст');
      await _tap(t, _save);
      expect(api.writes.single.gisAnswerText, 'Учебный текст');
      expect(find.textContaining('Выгрузите его'), findsNothing);
      expect(
        find.textContaining('Ответ сохранён в приложении'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Недоступный справочник не меняет подпись сохранённого исполнителя',
    (t) async {
      final api = await _open(t, directoryError: true);
      expect(find.textContaining(_person.fullName), findsOneWidget);
      expect(
        find.textContaining('Ответ уйдёт от текущего пользователя'),
        findsNothing,
      );
      await _type(t, 'Ответ без изменения исполнителя');
      await _tap(t, _save);
      expect(api.writes.single.gisAnswerExecutorGuid, _person.gisGuid);
    },
  );

  testWidgets(
    'Статус исполнения и автоматическая отправка сохраняются только после явного действия',
    (t) async {
      final api = await _open(t);
      final done = find.text('Отметить обращение исполненным');
      final automatic = find.text('Отправить ответ заявителю автоматически');
      await _tap(t, done);
      await _tap(t, done);
      expect(t.widget<FilledButton>(_save).onPressed, isNull);
      await _tap(t, done);
      await _tap(t, automatic);
      expect(api.writes, isEmpty);
      await _tap(t, _save);
      expect(api.writes.single.gisAnswerMarkDone, isFalse);
      expect(api.writes.single.gisAnswerAutoSend, isFalse);
      expect(api.writes.single.gisAnswerText, _previous);
    },
  );

  testWidgets(
    'При превышении лимита видна причина, ровно 10 000 символов проходят',
    (t) async {
      final api = await _open(t);
      final limit = 'Пример. ' * 1250;
      await _type(t, '$limit!');
      expect(t.widget<FilledButton>(_save).onPressed, isNull);
      expect(find.textContaining('Сократите ответ на 1 симв.'), findsOneWidget);
      expect(api.writes, isEmpty);
      final exact = '${limit.trimRight()}Я';
      await _type(t, exact);
      await _tap(t, _save);
      expect(api.writes.single.gisAnswerText, exact);
      expect(api.writes.single.gisAnswerText!.runes.length, 10000);
    },
  );

  testWidgets('Ответ для чтения нельзя изменить с клавиатуры или кнопками', (
    t,
  ) async {
    final api = await _open(t, canEdit: false);
    expect(t.widget<TextField>(_answer).readOnly, isTrue);
    expect(find.byKey(const Key('gis_answer_edit_btn')), findsNothing);
    expect(t.widget<FilledButton>(_save).onPressed, isNull);
    for (final item in t.widgetList<SwitchListTile>(
      find.byType(SwitchListTile),
    )) {
      expect(item.onChanged, isNull);
    }
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Список'), findsOneWidget);
    expect(api.writes, isEmpty);
  });

  testWidgets(
    'После входящего обновления возврат к старому тексту — несохранённая правка',
    (t) async {
      await _open(t);
      final scope = ProviderScope.containerOf(
        t.element(find.byType(GisAppealCard)),
        listen: false,
      );
      scope
          .read(realtimeEventBusProvider)
          .publish(
            RealtimeDomainEvent(
              entityType: 'incident',
              entityId: '42',
              entityIdInt: 42,
              action: RealtimeAction.update,
              rawAction: 'update',
              receivedAt: DateTime.now(),
              entityData: const {'gis_answer_text': 'Новый серверный ответ'},
            ),
          );
      await t.pumpAndSettle();
      expect(_value(t), 'Новый серверный ответ');
      await _type(t, _previous);
      expect(t.widget<FilledButton>(_save).onPressed, isNotNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await _tap(t, find.text('Продолжить правку'));
      expect(_value(t), _previous);
    },
  );

  testWidgets(
    'Пустой новый ответ не записывается, настройки можно сохранить отдельно',
    (t) async {
      final api = await _open(t, text: null);
      await _type(t, '   ');
      expect(t.widget<FilledButton>(_save).onPressed, isNull);
      expect(find.text('Введите текст ответа.'), findsOneWidget);
      await _tap(t, find.text('Отметить обращение исполненным'));
      await _tap(t, _save);
      expect(api.writes.single.gisAnswerMarkDone, isFalse);
      expect(find.textContaining('Настройки сохранены'), findsOneWidget);
    },
  );

  testWidgets('Если сервис вернул прежний ответ, текст оператора не теряется', (
    t,
  ) async {
    final api = await _open(t);
    api.staleAnswer = true;
    await _type(t, _long);
    await _tap(t, _save);
    expect(_value(t), _long);
    expect(find.textContaining('Сохранение не подтверждено'), findsOneWidget);
    expect(find.textContaining('Ответ сохранён в приложении'), findsNothing);
    expect(api.writes, hasLength(1));
  });
}
