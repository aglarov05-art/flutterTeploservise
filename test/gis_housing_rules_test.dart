import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/utils/gis_validators.dart';
import 'package:teploservice_flutter/widgets/bulk_fields_sheet.dart';

void main() {
  test('Создание РСО и явная очистка реквизитов не меняют соседние поля', () {
    final create = AccountCreate(
      locationId: 1,
      accountNumber: '0001',
      gisAccountType: 'ЛС РСО',
    );
    expect(create.toJson()['gis_account_type'], 'ЛС РСО');
    final changes = AccountUpdate(
      gisAccountType: 'ЛС ТКО',
      clearedFields: {'gis_is_tenant', 'gis_entrance_number'},
    );
    expect(changes.toJson(), {
      'gis_account_type': 'ЛС ТКО',
      'gis_is_tenant': null,
      'gis_entrance_number': null,
    });
    expect(AccountUpdate().toJson(), isEmpty);
  });

  test('Правила площади, признака нанимателя и доли платы', () {
    expect(gisAccountAreaError('', 'ЛС РСО'), isNull);
    expect(gisAccountAreaError('', 'ЛС УО'), isNotNull);
    expect(gisAccountAreaError('0', null), isNotNull);
    expect(gisAccountAreaError('30,1256', 'ЛС УО'), isNull);
    expect(gisAccountAreaError('30,12567', 'ЛС УО'), isNotNull);
    for (final type in ['ЛС КР', 'ЛС ОГВ/ОМС', 'ЛС ТКО']) {
      expect(gisTenantAllowed(type), isFalse);
    }
    const field = BulkField('gis_payment_share', 'Доля', number: true);
    for (final text in ['0', '101', '-1', '50,5', 'NaN']) {
      expect(gisShareError(text), isNotNull);
      expect(() => field.encode(text), throwsFormatException);
    }
    for (final text in ['1', '50.0', '100']) {
      expect(gisShareError(text), isNull);
      expect(field.encode(text), greaterThan(0));
    }
  });

  test('ЕГРП допускает условный номер либо полную пару', () {
    expect(gisEgrpError('123', '', ''), isNull);
    expect(gisEgrpError('', '123', '2020-05-04'), isNull);
    expect(gisEgrpError('', '123', ''), isNotNull);
    expect(gisEgrpError('', '', '04.05.2020'), isNotNull);
    expect(gisEgrpError('', '123', '31.02.2020'), isNotNull);
  });
}
