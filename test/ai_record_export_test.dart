import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/ai_report.dart';
import 'package:teploservice_flutter/services/ai_record_export.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

AiReportPreview _preview(int count) => AiReportPreview.fromJson({
  'title': 'Жильцы',
  'period': 'Декабрь 2026',
  'metrics': {'Найдено': '$count'},
  'notes': [],
  'local_total': count,
  'has_data': true,
  'snapshot': 'opaque-snapshot',
  'prepared_at': '2026-12-17T00:00:00Z',
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'ADMIN получает scope.all_objects из /permissions/me без клиентского обхода прав',
    () async {
      final dio = Dio();
      addTearDown(dio.close);
      var admin = true;
      final permissions = {
        'report.read': true,
        'scope.all_objects': true,
        'heating_network.read': false,
      };
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            expect(request.path, '/permissions/me');
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: {'is_admin': admin, 'permissions': permissions},
              ),
            );
          },
        ),
      );
      final service = PermissionService(dio);
      expect((await service.loadFromServer())!.canSearchAiRecords, isTrue);
      admin = false;
      expect((await service.loadFromServer())!.canSearchAiRecords, isFalse);
      admin = true;
      permissions.remove('scope.all_objects');
      expect((await service.loadFromServer())!.canSearchAiRecords, isFalse);
    },
  );

  test(
    'Только полный список. Кириллица, разные столбцы, кавычки и формулы CSV',
    () {
      final preview = _preview(2);
      const records = [
        {
          'ФИО': 'Иванов; "Иван"',
          'ЛС': '00022',
          'Телефон': '+7 (000) 000-00-01',
        },
        {'ФИО': 'Пётр\nПетров', 'ЛС': '4422', 'Заметка': '  =2+5'},
      ];
      expect(
        () => AiRecordExport(preview, [records.first]),
        throwsFormatException,
      );
      final list = AiRecordExport(preview, records);
      expect(list.clipboard(), contains('ФИО · Пётр\nПетров'));
      expect(list.clipboard(), contains('ЛС · 00022'));
      expect(list.clipboard(), isNot(contains('opaque-snapshot')));
      final csv = list.csv();
      expect(csv.take(3), [0xef, 0xbb, 0xbf]);
      expect(utf8.decode(csv), '''
"ФИО";"ЛС";"Телефон";"Заметка"\r
"Иванов; ""Иван""";"'00022";"'+7 (000) 000-00-01";""\r
"Пётр
Петров";"4422";"";"'  =2+5"\r
''');
    },
  );

  test('PDF списка поддерживает длинные записи и более 20 страниц', () async {
    final rows = [
      for (var i = 0; i < 500; i++)
        {
          'ФИО': 'Пётр Петров $i',
          'ЛС': '000$i',
          'Примечание': i == 0
              ? 'Проверка длинного текста. ' * 500
              : 'Проверка',
        },
    ];
    final bytes = await AiRecordExport(_preview(rows.length), rows).pdf();
    final pdf = latin1.decode(bytes);
    expect(pdf, startsWith('%PDF-'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(20));
  });
}
