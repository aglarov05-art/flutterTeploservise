import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/screens/pd_extra_screen.dart';
import 'package:teploservice_flutter/services/gis_details_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

const _field = 'gis_recalc_reason';
const _version = '2026-12-01T12:34:56.012345';
const _newVersion = '2026-12-01T13:00:00.012345';

class _Rights extends PermissionStateNotifier {
  final bool editable;
  _Rights(this.editable);
  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.accountUpdate: editable,
    },
  );
}

class _Connection extends Notifier<bool> {
  @override
  bool build() => false;
  void goOffline(bool value) => state = value;
}

final _offline = NotifierProvider<_Connection, bool>(_Connection.new);

class _Document {
  bool conflict = false;
  final writes = <RequestOptions>[];
  final data = <String, dynamic>{
    'id': 7,
    _field: 'Замена счётчика',
    'updated_at': _version,
  };

  Future<ProviderContainer> show(
    WidgetTester tester, {
    bool canEdit = true,
  }) async {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          if (request.path.startsWith('/gis/details/pd/')) {
            handler.resolve(
              Response(
                requestOptions: request,
                data: const [],
                statusCode: 200,
              ),
            );
            return;
          }
          if (request.method == 'PUT') {
            writes.add(request);
            if (conflict) {
              conflict = false;
              data.addAll({
                _field: 'Перерасчёт на сервере',
                'updated_at': _newVersion,
              });
              handler.reject(
                DioException.badResponse(
                  statusCode: 409,
                  requestOptions: request,
                  response: Response(
                    requestOptions: request,
                    statusCode: 409,
                    data: {
                      'detail': {
                        'code': 'conflict',
                        'current_entity': Map.of(data),
                      },
                    },
                  ),
                ),
              );
              return;
            }
            data.addAll(request.data as Map<String, dynamic>);
          }
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: request,
              data: Map.of(data),
              statusCode: 200,
            ),
          );
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          permissionStateProvider.overrideWith(() => _Rights(canEdit)),
          isOfflineProvider.overrideWith((ref) => ref.watch(_offline)),
          canEditOfflineProvider.overrideWithValue(true),
          gisDetailsServiceProvider.overrideWithValue(GisDetailsService(dio)),
        ],
        child: MaterialApp(
          home: PdExtraScreen(
            documentId: 7,
            documentTitle: 'ПД',
            initialDocument: Map.of(data),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(PdExtraScreen)),
      listen: false,
    );
  }
}

void main() {
  final title = find.text('Основание перерасчёта ЖКУ');
  final save = find.widgetWithText(FilledButton, 'Сохранить');

  testWidgets(
    'Пустое основание сохраняется как null с версией, суммы не меняются',
    (tester) async {
      final doc = _Document();
      await doc.show(tester);
      await tester.tap(title);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(doc.writes.single.path, '/payment-documents/7');
      expect(doc.writes.single.data, {_field: null});
      expect(doc.writes.single.headers['If-Unmodified-Since'], _version);
      expect(
        find.textContaining('Корректировка начислений за ЖКУ'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Обрыв связи и 409 сохраняют черновик до решения сотрудника', (
    tester,
  ) async {
    final doc = _Document()..conflict = true;
    final container = await doc.show(tester);
    await tester.tap(title);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'По акту');
    final connection = container.read(_offline.notifier);
    connection.goOffline(true);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).enabled, isFalse);
    expect(find.text('По акту'), findsOneWidget);
    connection.goOffline(false);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('По акту'), findsOneWidget);
    expect(tester.widget<FilledButton>(save).enabled, isFalse);
    await tester.tap(find.text('Оставить мой ввод'));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(doc.writes, hasLength(2));
    expect(doc.writes.last.headers['If-Unmodified-Since'], _newVersion);
    expect(doc.writes.last.data, {_field: 'По акту'});
  });

  testWidgets('Без права изменения доступен только просмотр основания', (
    tester,
  ) async {
    final doc = _Document();
    await doc.show(tester, canEdit: false);
    expect(find.text('Замена счётчика'), findsOneWidget);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(doc.writes, isEmpty);
  });
}
