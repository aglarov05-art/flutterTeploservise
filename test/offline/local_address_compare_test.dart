import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/local_address_compare_screen.dart';
import 'package:teploservice_flutter/services/local_address_compare.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/cp1251.dart';

class _ReadPermissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.savedLocationRead: true,
      PermissionKey.dataExport: true,
    },
  );
}

void main() {
  test(
    'CSV UTF-8 и CP1251, кавычки, строки с переносами и отдельная квартира',
    () {
      final text =
          'ЛС;Адрес;Квартира\r\n42;"ул. Ёлочная, д. 10";5\r\n43;"ул. Мира,\nд. 9";17';
      for (final bytes in [utf8.encode(text), cp1251Encode(text)]) {
        final table = readAddressTable(('список.csv', bytes));
        expect(table.column, 1);
        final compared = compareLocalAddresses((
          table.addresses(true),
          ['улица Елочная дом 10 кв. 5', 'Мира 9, кв. 18'],
          true,
        ));
        expect(compared.map((e) => e.status), [
          AddressMatch.equal,
          AddressMatch.missing,
        ]);
        expect(
          compareLocalAddresses((
            table.addresses(false),
            ['Мира 9'],
            false,
          )).last.status,
          AddressMatch.equal,
        );
      }
    },
  );

  test('XLSX с общими строками, пропущенными столбцами и встроенным текстом', () {
    final book = Archive()
      ..addFile(
        ArchiveFile.string(
          'xl/workbook.xml',
          '<workbook><sheets><sheet r:id="r2"/></sheets></workbook>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/_rels/workbook.xml.rels',
          '<Relationships><Relationship Id="r2" Target="worksheets/sheet2.xml"/></Relationships>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/sharedStrings.xml',
          '<sst><si><t>Адрес</t></si></sst>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/worksheets/sheet2.xml',
          '<worksheet><sheetData><row><c t="s" r="C1"><v>0</v></c></row>'
              '<row><c r="A2"><v>15</v></c><c r="C2" t="inlineStr"><is><t>Мира, 17</t></is></c></row>'
              '</sheetData></worksheet>',
        ),
      );
    final parsed = readAddressTable((
      'страницы.xlsx',
      Uint8List.fromList(ZipEncoder().encode(book)),
    ));
    expect(parsed.column, 2);
    expect(parsed.addresses(false), ['Мира, 17']);
  });

  test('Одноколоночная выгрузка без заголовка и пробелов после сокращений', () {
    final table = readAddressTable((
      'дома.csv',
      utf8.encode('ул.Мира, д.19, кв.7\nул.Мира, д.18, кв.6'),
    ));
    expect(table.header, isFalse);
    expect(table.width, 1);
    final compared = compareLocalAddresses((
      table.addresses(true),
      ['Мира 19 квартира 7', 'кв. 6'],
      true,
    ));
    expect(compared.map((r) => r.status), [
      AddressMatch.equal,
      AddressMatch.missing,
    ]);
  });

  test('Дубли, пустой адрес, номер дома и сохранение CSV', () {
    final compared = compareLocalAddresses((
      ['Мира 5', 'Мира 50', '', '=1+1'],
      ['ул. Мира, д. 5', 'Мира 5 кв.3'],
      false,
    ));
    expect(compared.map((r) => r.status), [
      AddressMatch.ambiguous,
      AddressMatch.missing,
      AddressMatch.invalid,
      AddressMatch.invalid,
    ]);
    final csv = utf8.decode(exportLocalMatches(compared));
    expect(csv, contains('Несколько совпадений'));
    expect(csv, contains("'=1+1"));
  });

  testWidgets('Сверка без HTTP по локальным домам пропускает заглушки', (
    tester,
  ) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      await db
          .into(db.savedLocations)
          .insert(const SavedLocationsCompanion(name: Value('Мира 19')));
      await db
          .into(db.savedLocations)
          .insert(
            const SavedLocationsCompanion(
              name: Value('Мира 18'),
              isStub: Value(true),
            ),
          );
    });
    final bytes = utf8.encode('Адрес\nМира 19\nМира 18');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          permissionStateProvider.overrideWith(_ReadPermissions.new),
        ],
        child: MaterialApp(
          home: LocalAddressCompareScreen(
            filePickerOverride: () async => PlatformFile(
              name: 'дома.csv',
              size: bytes.length,
              bytes: bytes,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Дома на устройстве'));
    await tester.pumpAndSettle();
    for (final title in ['Выбрать список', 'Сверить адреса']) {
      await tester.runAsync(() => tester.tap(find.text(title)));
      await tester.pump();
      for (
        var i = 0;
        i < 150 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }
    expect(find.text('Совпало 1 из 2'), findsOneWidget);
    expect(find.text('Сохранить все строки в CSV'), findsOneWidget);
  });
}
