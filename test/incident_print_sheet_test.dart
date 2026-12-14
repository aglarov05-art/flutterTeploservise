import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/comment_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/print_service.dart';
import 'package:teploservice_flutter/utils/web_print.dart';
import 'package:teploservice_flutter/widgets/incident_print_sheet.dart';

import 'incident_print_fonts.dart';

final _save = find.byKey(const Key('incident_pdf_save'));
final _print = find.byKey(const Key('incident_pdf_print'));
final _chat = find.byKey(const Key('incident_print_chat'));

class _Rights extends PermissionStateNotifier {
  _Rights(this.initial);
  final Map<String, bool> initial;

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.incidentRead: true,
      PermissionKey.dataExport: true,
      PermissionKey.incidentCommentRead: true,
      ...initial,
    },
  );

  void change(Map<String, bool> updates) =>
      state = state.copyWith(permissions: {...state.permissions, ...updates});
}

class _Comments extends Fake implements CommentService {
  final requested = <int>[];
  Completer<List<IncidentComment>>? pending;
  bool fail = false;

  @override
  Future<List<IncidentComment>> getComments(
    int incidentId, {
    int? afterId,
    DateTime? since,
    int? limit,
  }) async {
    requested.add(incidentId);
    if (fail) throw StateError('Test failure');
    return pending?.future ??
        [
          IncidentComment(
            id: 1,
            incidentId: incidentId,
            text: 'Принято',
            createdAt: '2026-12-14T09:30:00',
          ),
        ];
  }
}

class _Cache extends Fake implements SyncRepository {
  final requested = <int>[];
  @override
  Stream<List<IncidentComment>> watchComments(int incidentId) {
    requested.add(incidentId);
    return Stream.value(const []);
  }
}

class _Fixture {
  final incidents = [
    for (final id in [101, 102, 103])
      IncidentResponse(
        id: id,
        title: 'Проверка отопления $id',
        status: IncidentStatus.open,
      ),
  ];
  late final filtered = [incidents.last, incidents[1]];
  final comments = _Comments();
  final cache = _Cache();
  final saved = <(String, Uint8List)>[];
  final printed = <(String, Uint8List)>[];
  late final _Rights rights;

  Future<void> open(
    WidgetTester tester, {
    bool single = false,
    bool offline = false,
    bool emptyFilter = false,
    Map<String, bool> permissions = const {},
  }) async {
    rights = _Rights(permissions);
    final printer = PrintService(
      isWebOverride: true,
      isDesktopOverride: false,
      webPrinter: ({required bytes, required fileName}) async {
        printed.add((fileName, bytes));
        return WebPrintOutcome.printed;
      },
      fallbackExporter:
          ({required bytes, required fileName, mimeType, subject}) async =>
              null,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          permissionStateProvider.overrideWith(() => rights),
          isOfflineProvider.overrideWithValue(offline),
          commentServiceProvider.overrideWithValue(comments),
          syncRepositoryProvider.overrideWithValue(cache),
          printServiceProvider.overrideWithValue(printer),
          incidentPdfSaveProvider.overrideWithValue((bytes, name) async {
            saved.add((name, bytes));
            return name;
          }),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showIncidentPrintSheet(
                  context,
                  ref,
                  incidents: single ? [incidents.first] : incidents,
                  filtered: single
                      ? null
                      : emptyFilter
                      ? []
                      : filtered,
                  scope: 'Все участки',
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      ),
    );
    await _tap(tester, find.text('Открыть'));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void _expectPdf((String, Uint8List) document, String name, int pages) {
  expect(document.$1, name);
  final pdf = latin1.decode(document.$2);
  expect(pdf, startsWith('%PDF-'));
  expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf), hasLength(pages));
}

void main() {
  registerIncidentPrintFonts();

  testWidgets(
    'на узком экране можно выбрать все инциденты и сохранить таблицу без переписки',
    (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final app = _Fixture();
      await app.open(tester);
      expect(find.text('Печать журнала'), findsOneWidget);
      expect(find.text('Все участки'), findsOneWidget);
      expect(find.text('Инцидентов в документе · 3'), findsOneWidget);
      expect(_chat, findsNothing);
      await _tap(tester, find.text('По фильтру · 2'));
      expect(find.text('Инцидентов в документе · 2'), findsOneWidget);
      await _tap(tester, find.text('Все · 3'));
      await _tap(tester, find.text('Карточки'));
      expect(tester.widget<SwitchListTile>(_chat).value, isFalse);
      await _tap(tester, _chat);
      await _tap(tester, find.text('Таблица'));
      expect(_chat, findsNothing);
      expect(find.text('Инцидентов в документе · 3'), findsOneWidget);
      expect(
        tester.getTopLeft(_save).dy,
        greaterThan(tester.getTopLeft(_print).dy),
      );
      await _tap(tester, _save);
      _expectPdf(app.saved.single, 'Журнал инцидентов.pdf', 1);
      expect(app.printed, isEmpty);
      expect(app.comments.requested, isEmpty);
      expect(find.text('PDF сохранён'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('печать карточек по фильтру запрашивает только выбранные чаты', (
    tester,
  ) async {
    final app = _Fixture();
    await app.open(tester);
    // Обновление журнала после открытия не меняет ни одну выборку в окне.
    app.incidents.clear();
    app.filtered.clear();
    await _tap(tester, find.text('По фильтру · 2'));
    expect(find.text('Все · 3'), findsOneWidget);
    expect(find.text('Инцидентов в документе · 2'), findsOneWidget);
    await _tap(tester, find.text('Карточки'));
    await _tap(tester, _chat);
    await _tap(tester, _print);
    expect(app.comments.requested, [103, 102]);
    expect(app.saved, isEmpty);
    _expectPdf(app.printed.single, 'Карточки инцидентов.pdf', 2);
    expect(find.text('Открыт диалог печати браузера'), findsOneWidget);
  });

  testWidgets(
    'пустой фильтр блокирует обе команды, возврат к полному списку восстанавливает их',
    (tester) async {
      final app = _Fixture();
      await app.open(tester, emptyFilter: true);
      await _tap(tester, find.text('По фильтру · 0'));
      for (final button in [_save, _print]) {
        expect(tester.widget<ButtonStyleButton>(button).enabled, isFalse);
      }
      await _tap(tester, find.text('Все · 3'));
      for (final button in [_save, _print]) {
        expect(tester.widget<ButtonStyleButton>(button).enabled, isTrue);
      }
    },
  );

  testWidgets('без чтения инцидентов или без выгрузки окно не открывается', (
    tester,
  ) async {
    final app = _Fixture();
    await app.open(tester, permissions: {PermissionKey.incidentRead: false});
    expect(_save, findsNothing);
    app.rights.change({
      PermissionKey.incidentRead: true,
      PermissionKey.dataExport: false,
    });
    await _tap(tester, find.text('Открыть'));
    expect(_print, findsNothing);
    expect(app.comments.requested, isEmpty);
  });

  testWidgets(
    'без права на переписку одиночная карточка печатается без запроса чата',
    (tester) async {
      final app = _Fixture();
      await app.open(
        tester,
        single: true,
        permissions: {PermissionKey.incidentCommentRead: false},
      );
      expect(find.text('Печать инцидента'), findsOneWidget);
      expect(find.text('№101'), findsOneWidget);
      expect(find.text('Таблица'), findsNothing);
      expect(_chat, findsNothing);
      await _tap(tester, _print);
      expect(app.comments.requested, isEmpty);
      _expectPdf(app.printed.single, 'Инцидент №101.pdf', 1);
    },
  );

  testWidgets('без сети одиночная карточка использует локальную переписку', (
    tester,
  ) async {
    final app = _Fixture();
    await app.open(tester, single: true, offline: true);
    expect(find.textContaining('Без сети'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(_chat).value, isTrue);
    await _tap(tester, _save);
    expect(app.cache.requested, [101]);
    expect(app.comments.requested, isEmpty);
    _expectPdf(app.saved.single, 'Инцидент №101.pdf', 1);
  });

  testWidgets('ошибка загрузки чата оставляет выбор сохранить без переписки', (
    tester,
  ) async {
    final app = _Fixture();
    app.comments.fail = true;
    await app.open(tester, single: true);
    await _tap(tester, _save);
    expect(
      find.textContaining('Не удалось загрузить переписку'),
      findsOneWidget,
    );
    expect(app.saved, isEmpty);
    await _tap(tester, _chat);
    await _tap(tester, _save);
    expect(app.comments.requested, [101]);
    _expectPdf(app.saved.single, 'Инцидент №101.pdf', 1);
  });

  testWidgets(
    'закрытие окна во время загрузки отменяет выгрузку и следующие запросы',
    (tester) async {
      final app = _Fixture();
      final pending = Completer<List<IncidentComment>>();
      app.comments.pending = pending;
      await app.open(tester);
      await _tap(tester, find.text('Карточки'));
      await _tap(tester, _chat);
      await tester.tap(_save);
      await tester.pump();
      expect(app.comments.requested, [101]);
      await _tap(tester, find.byTooltip('Закрыть'));
      pending.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('Печать журнала'), findsNothing);
      expect(app.comments.requested, [101]);
      expect(app.saved, isEmpty);
    },
  );

  testWidgets('отзыв права на выгрузку во время чтения чата прерывает печать', (
    tester,
  ) async {
    final app = _Fixture();
    final pending = Completer<List<IncidentComment>>();
    app.comments.pending = pending;
    await app.open(tester, single: true);
    await tester.tap(_print);
    await tester.pump();
    expect(find.textContaining('Загрузка переписки'), findsOneWidget);
    app.rights.change({PermissionKey.dataExport: false});
    pending.complete([]);
    await tester.pumpAndSettle();
    expect(find.textContaining('Права доступа изменились'), findsOneWidget);
    expect(app.printed, isEmpty);
    expect(app.saved, isEmpty);
  });
}
