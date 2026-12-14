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

Future<void> _tapAndWait(WidgetTester tester, String title) async {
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
          '<sst><si><t>Адрес</t></si><si><t>№ квартиры</t></si></sst>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/worksheets/sheet2.xml',
          '<worksheet><sheetData><row><c t="s" r="C1"><v>0</v></c><c t="s" r="D1"><v>1</v></c></row>'
              '<row><c r="A2"><v>15</v></c><c r="C2" t="inlineStr"><is><t>Мира, 17</t></is></c>'
              '<c r="D2"><v>5.0</v></c></row>'
              '</sheetData></worksheet>',
        ),
      );
    final parsed = readAddressTable((
      'страницы.xlsx',
      Uint8List.fromList(ZipEncoder().encode(book)),
    ));
    expect(parsed.column, 2);
    expect(parsed.addresses(false), ['Мира, 17']);
    final matches = compareLocalAddresses((
      parsed.addresses(true),
      ['Мира 17 кв.50', 'Мира 17 кв.005'],
      true,
    ));
    expect(matches.single.status, AddressMatch.equal);
    expect(matches.single.reference, 'Мира 17 кв.005');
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

  testWidgets('Два файла можно повторно сверить по домам и по квартирам', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final contents = [
      'Улица;Дом;Кв.\nМира;10;05-А\nМира;11;9',
      'Адрес\nул. Мира 10 кв.5А\nул. Мира 11 кв.19',
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [permissionStateProvider.overrideWith(_ReadPermissions.new)],
        child: MaterialApp(
          home: LocalAddressCompareScreen(
            compareApartments: true,
            filePickerOverride: () async {
              final bytes = utf8.encode(contents.removeAt(0));
              return PlatformFile(
                name: 'файл.csv',
                size: bytes.length,
                bytes: bytes,
              );
            },
          ),
        ),
      ),
    );
    await _tapAndWait(tester, 'Выбрать список');
    await _tapAndWait(tester, 'Выбрать эталон');
    await _tapAndWait(tester, 'Дома на устройстве');
    await _tapAndWait(tester, 'Второй файл');
    await _tapAndWait(tester, 'Сверить адреса');
    expect(find.text('Совпало 1 из 2'), findsOneWidget);
    await _tapAndWait(tester, 'Учитывать номер квартиры');
    expect(find.text('Совпало 1 из 2'), findsNothing);
    await _tapAndWait(tester, 'Сверить адреса');
    expect(find.text('Совпало 2 из 2'), findsOneWidget);
  });

  testWidgets(
    'Поквартирная сверка показывает обе строки с общим ЛС как спорные',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final contents = [
        'Адрес\nМира 10 кв. 1\nМира 11 кв. 1',
        'ЛС;Адрес\n007;ул. Мира 10 кв. 1\n007;ул. Мира 11 кв. 1',
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            permissionStateProvider.overrideWith(_ReadPermissions.new),
          ],
          child: MaterialApp(
            home: LocalAddressCompareScreen(
              compareApartments: true,
              filePickerOverride: () async {
                final bytes = utf8.encode(contents.removeAt(0));
                return PlatformFile(
                  name: 'файл.csv',
                  size: bytes.length,
                  bytes: bytes,
                );
              },
            ),
          ),
        ),
      );
      for (final title in [
        'Выбрать список',
        'Выбрать эталон',
        'Сверить адреса',
      ]) {
        await _tapAndWait(tester, title);
      }
      expect(find.text('Совпало 0 из 2'), findsOneWidget);
      expect(find.text('Требуют проверки · 2'), findsOneWidget);
      expect(
        find.text('Несколько строк претендуют на одну запись'),
        findsNWidgets(2),
      );
      await _tapAndWait(tester, 'Учитывать номер квартиры');
      await _tapAndWait(tester, 'Сверить адреса');
      expect(find.text('Совпало 2 из 2'), findsOneWidget);
    },
  );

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
      await _tapAndWait(tester, title);
    }
    expect(find.text('Совпало 1 из 2'), findsOneWidget);
    expect(find.text('Сохранить все строки в CSV'), findsOneWidget);
  });
}
