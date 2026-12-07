import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/announcement_models.dart';
import 'package:teploservice_flutter/models/gis_details_models.dart';
import 'package:teploservice_flutter/utils/error_message_mapper.dart';

void main() {
  group('Phase 4 Contract Audit (Flutter <-> Backend)', () {
    test('CONT-01: StaffAnnouncementItem сохраняет серверный updated_at для If-Unmodified-Since', () {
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
      expect(item.updatedAt, isNot(equals(item.createdAt.toUtc().toIso8601String())));
    });

    test('CONT-05: GisParamValue и GisParamSaveResult парсят серверный updated_at', () {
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
    });

    test('CONT-06: ErrorMessageMapper извлекает русский текст из кастомного 400 Validation Error бэкенда', () {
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
                'msg': 'Value error, Код «heating» занят базовой услугой приложения',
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

    test('CONT-06: ErrorMessageMapper извлекает message из вложенного detail-словаря (409/422) и скрывает голый Validation Error', () {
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
    });
  });
}
