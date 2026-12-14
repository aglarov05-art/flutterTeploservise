import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/announcement_models.dart';
import 'package:teploservice_flutter/models/gis_details_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/widgets/select_with_custom_input.dart';
import 'package:teploservice_flutter/screens/extra_services_screen.dart';
import 'package:teploservice_flutter/screens/gis_params_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/gis_executor_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/utils/error_message_mapper.dart';
import 'package:teploservice_flutter/utils/offline_write.dart';

class _GisEditor extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.savedLocationRead: true,
      PermissionKey.savedLocationUpdate: true,
    },
  );
}

Dio _mockApi(Object Function(RequestOptions) reply) {
  final dio = Dio();
  addTearDown(dio.close);
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (req, handler) {
        final data = reply(req);
        if (data is DioException) {
          handler.reject(data);
        } else {
          handler.resolve(
            Response(requestOptions: req, statusCode: 200, data: data),
          );
        }
      },
    ),
  );
  return dio;
}

Future<RealtimeEventBus> _showScreen(
  WidgetTester tester,
  Widget screen,
  Dio dio,
) async {
  final bus = RealtimeEventBus();
  addTearDown(bus.dispose);
  await tester.binding.setSurfaceSize(const Size(1024, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (screen is GisParamsScreen) ...[
          permissionStateProvider.overrideWith(_GisEditor.new),
          writeAccessProvider.overrideWithValue(true),
        ],
        dioProvider.overrideWithValue(dio),
        realtimeEventBusProvider.overrideWithValue(bus),
      ],
      child: MaterialApp(home: screen),
    ),
  );
  await tester.pumpAndSettle();
  return bus;
}

void main() {
  group('Phase 4 Contract Audit (Flutter <-> Backend)', () {
    const created = '2026-12-07T08:00:00.123456+00:00';
    const updated = '2026-12-07T09:35:12.654321+00:00';

    test(
      'CONT-02/04: первая правка использует created_at, следующие — updated_at',
      () {
        expect(serverVersionOf({}), isNull);
        expect(
          serverVersionOf({'created_at': created, 'updated_at': null}),
          created,
        );
        expect(
          serverVersionOf({'created_at': created, 'updated_at': updated}),
          updated,
        );
      },
    );

    test(
      'CONT-04: версия исполнителя передаётся в заголовке и обновляется',
      () async {
        final executor = GisExecutor.fromJson({'id': 5, 'created_at': created});
        RequestOptions? request;
        final service = GisExecutorService(
          _mockApi((req) {
            request = req;
            return {'id': 5, 'created_at': created, 'updated_at': updated};
          }),
        );
        final saved = await service.update(5, {
          'is_default': true,
        }, ifUnmodifiedSince: executor.version);
        expect(request?.headers['If-Unmodified-Since'], created);
        expect(request?.data, {'is_default': true});
        expect(saved.version, updated);
      },
    );

    testWidgets(
      'CONT-04/06: правка услуги передаёт версию и показывает причину 400',
      (tester) async {
        const message = 'Название услуги не входит в справочник';
        RequestOptions? update;
        final dio = _mockApi((req) {
          if (req.method == 'PUT') {
            update = req;
            return DioException(
              requestOptions: req,
              type: DioExceptionType.badResponse,
              response: Response(
                requestOptions: req,
                statusCode: 400,
                data: {
                  'detail': 'Validation Error',
                  'errors': [
                    {'field': 'name', 'message': 'Value error, $message'},
                  ],
                },
              ),
            );
          }
          if (req.path.endsWith('portal-catalog')) {
            return {
              'items': [
                {'name': 'Автостоянка', 'kind': 'Дополнительная'},
              ],
            };
          }
          return {
            'items': [
              {
                'id': 10,
                'name': 'Парковка',
                'code': 'parking',
                'is_active': true,
                'gis_service_name': 'Автостоянка',
                'unit': 'fixed',
                'created_at': created,
                'updated_at': updated,
              },
            ],
          };
        });
        await _showScreen(tester, const ExtraServicesScreen(), dio);
        await tester.tap(find.byIcon(Icons.more_horiz_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Изменить'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();
        expect(update?.headers['If-Unmodified-Since'], updated);
        expect(find.text(message), findsOneWidget);
        expect(find.text('Validation Error'), findsNothing);
      },
    );

    testWidgets(
      'CONT-05: ГИС игнорирует чужую группу и повторно отправляет версию PUT',
      (tester) async {
        final versions = <String?>[];
        var loads = 0;
        final dio = _mockApi((req) {
          if (req.path.endsWith('catalog')) {
            return {
              'groups': [
                {
                  'key': 'house_info',
                  'owner_type': 'house',
                  'title': 'Информация',
                  'params': [
                    {'name': 'Год'},
                  ],
                },
              ],
            };
          }
          if (req.method == 'PUT') {
            versions.add(req.headers['If-Unmodified-Since'] as String?);
            return {
              'params': (req.data as Map)['params'],
              'updated_at': updated,
            };
          }
          loads++;
          return [
            {'param_name': 'Год', 'value': '1990', 'created_at': created},
          ];
        });
        final bus = await _showScreen(
          tester,
          const GisParamsScreen(
            ownerType: 'house',
            ownerId: 3,
            groupKey: 'house_info',
            ownerTitle: 'Дом',
          ),
          dio,
        );
        bus.publish(
          RealtimeDomainEvent.fromActionMap({
            'entity_type': 'gis_parameter',
            'action_type': 'update',
            'parent_id': 3,
            'changes': {'owner_type': 'house', 'group_key': 'house_networks'},
          }),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(loads, 1);
        await tester.tap(find.text('Прочее'));
        await tester.pumpAndSettle();
        final field = find.descendant(
          of: find.byType(GisValueField),
          matching: find.byType(TextFormField),
        );
        for (final year in ['1991', '1992']) {
          expect(
            tester
                .widget<FloatingActionButton>(find.byType(FloatingActionButton))
                .onPressed,
            isNull,
          );
          await tester.enterText(field, year);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(FloatingActionButton));
          await tester.pumpAndSettle();
        }
        expect(versions, [created, updated]);
      },
    );

    test(
      'CONT-01: StaffAnnouncementItem сохраняет серверный updated_at для If-Unmodified-Since',
      () {
        final item = StaffAnnouncementItem.fromJson({
          'id': 15,
          'title': 'Отключение воды',
          'body': 'Плановые работы до 18:00',
          'priority': 'warning',
          'target_type': 'all',
          'target_location_ids': <int>[],
          'target_location_names': <String>[],
          'target_summary': 'Все дома организации',
          'starts_at': '2026-12-07T08:00:00+00:00',
          'expires_at': '2026-12-08T08:00:00+00:00',
          'show_on_every_launch': true,
          'force_fullscreen': false,
          'is_active': true,
          'status': 'active',
          'remaining_seconds': 3600,
          'views_accounts_count': 4,
          'views_total_count': 7,
          'created_at': '2026-12-07T08:00:00.123456+00:00',
          'updated_at': '2026-12-07T09:35:12.654321+00:00',
        });

        expect(item.updatedAt, '2026-12-07T09:35:12.654321+00:00');
        expect(
          item.updatedAt,
          isNot(equals(item.createdAt.toUtc().toIso8601String())),
        );
      },
    );

    test(
      'CONT-05: GisParamValue и GisParamSaveResult парсят серверный updated_at',
      () {
        final res = GisParamSaveResult.fromJson({
          'params': [
            {
              'id': 1,
              'param_name': 'Стадия жизненного цикла',
              'value': 'Эксплуатация',
              'updated_at': '2026-12-07T10:11:12.500000+00:00',
            },
          ],
          'warnings': <String>[],
          'updated_at': '2026-12-07T10:11:12.500000+00:00',
        });

        expect(res.updatedAt, '2026-12-07T10:11:12.500000+00:00');
        expect(res.params.single.updatedAt, '2026-12-07T10:11:12.500000+00:00');
      },
    );

    test(
      'CONT-06: 400 от validation_exception_handler использует field и message',
      () {
        final req = RequestOptions(path: '/extra-services/');
        final err = DioException(
          requestOptions: req,
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: req,
            statusCode: 400,
            data: {
              'detail': 'Validation Error',
              'errors': [
                {
                  'field': 'code',
                  'message':
                      'Value error, Код «heating» занят базовой услугой приложения',
                },
              ],
            },
          ),
        );

        expect(
          ErrorMessageMapper.map(err),
          'Код «heating» занят базовой услугой приложения',
        );
      },
    );

    test('CONT-06: совместимость с errors[].msg из Pydantic', () {
      final req = RequestOptions(path: '/extra-services/');
      final err = DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: req,
          statusCode: 400,
          data: {
            'detail': 'Validation Error',
            'errors': [
              {
                'loc': ['body', 'code'],
                'msg':
                    'Value error, Код «heating» занят базовой услугой приложения',
                'type': 'value_error',
              },
            ],
          },
        ),
      );

      expect(
        ErrorMessageMapper.map(err),
        'Код «heating» занят базовой услугой приложения',
      );
    });

    test(
      'CONT-06: ErrorMessageMapper извлекает message из вложенного detail-словаря (409/422) и скрывает голый Validation Error',
      () {
        final req = RequestOptions(path: '/resident-dossiers/1');
        final structured409 = DioException(
          requestOptions: req,
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: req,
            statusCode: 409,
            data: {
              'detail': {
                'code': 'conflict',
                'message': 'Анкета была изменена жильцом. Обновите карточку',
              },
            },
          ),
        );
        expect(
          ErrorMessageMapper.map(structured409),
          'Анкета была изменена жильцом. Обновите карточку',
        );

        final bareValidation = DioException(
          requestOptions: req,
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: req,
            statusCode: 400,
            data: {'detail': 'Validation Error'},
          ),
        );
        expect(
          ErrorMessageMapper.map(bareValidation),
          'Проверьте введённые данные и попробуйте ещё раз',
        );
      },
    );
  });
}
