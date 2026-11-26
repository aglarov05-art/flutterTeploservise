import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:teploservice_flutter/models/announcement_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/announcement_editor_screen.dart';
import 'package:teploservice_flutter/utils/dossier_validators.dart';

void main() {
  group('DossierValidators (partial save)', () {
    test('empty fields are allowed for partial save', () {
      expect(DossierValidators.validateSnils(''), isNull);
      expect(DossierValidators.validateInn(''), isNull);
      expect(DossierValidators.validatePassportSeries(''), isNull);
      expect(DossierValidators.validatePassportNumber(''), isNull);
      expect(DossierValidators.validateDeptCode(''), isNull);
      expect(DossierValidators.validateShare(''), isNull);
      expect(DossierValidators.validateEmail(''), isNull);
    });

    test('validates SNILS checksum and formatting', () {
      expect(DossierValidators.validateSnils('112-233-445 95'), isNull);
      expect(DossierValidators.validateSnils('11223344595'), isNull);
      expect(DossierValidators.formatSnils('11223344595'), '112-233-445 95');
      expect(DossierValidators.validateSnils('112-233-445 00'), isNotNull);
      expect(DossierValidators.validateSnils('12345'), isNotNull);
    });

    test('validates 12-digit INN checksum', () {
      expect(DossierValidators.validateInn('500100732259'), isNull);
      expect(DossierValidators.validateInn('500100732250'), isNotNull);
      expect(DossierValidators.validateInn('1234567890'), isNotNull);
    });

    test('validates passport and ownership share', () {
      expect(DossierValidators.validatePassportSeries('8205'), isNull);
      expect(DossierValidators.validatePassportSeries('82'), isNotNull);
      expect(DossierValidators.validatePassportNumber('123456'), isNull);
      expect(DossierValidators.validateDeptCode('052-001'), isNull);
      expect(DossierValidators.validateShare('1/1'), isNull);
      expect(DossierValidators.validateShare('1/2'), isNull);
      expect(DossierValidators.validateShare('3/2'), isNotNull);
    });
  });

  group('Permissions & Announcements models', () {
    test('PermissionKey contains dossier and announcement keys', () {
      expect(PermissionKey.allKeys, contains(PermissionKey.residentDossierRead));
      expect(PermissionKey.allKeys, contains(PermissionKey.residentDossierUpdate));
      expect(PermissionKey.allKeys, contains(PermissionKey.residentDossierVerify));
      expect(PermissionKey.allKeys, contains(PermissionKey.residentDossierDelete));
      expect(PermissionKey.allKeys, contains(PermissionKey.announcementRead));
      expect(PermissionKey.allKeys, contains(PermissionKey.announcementCreate));
      expect(PermissionKey.allKeys, contains(PermissionKey.announcementUpdate));
      expect(PermissionKey.allKeys, contains(PermissionKey.announcementDelete));
    });

    test('formatRemainingTime formats days, hours and minutes', () {
      expect(formatRemainingTime(0), 'завершено');
      expect(formatRemainingTime(90000), 'осталось 1 дн. 1 ч');
      expect(formatRemainingTime(7500), 'осталось 2 ч 5 мин');
    });

    testWidgets('AnnouncementEditorScreen renders live phone preview', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: AnnouncementEditorScreen(
              initialTargetType: 'account',
              initialAccountId: 42,
              initialAccountLabel: 'ЛС 00103500100 · Иванов И.И.',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Новое объявление жильцам'), findsOneWidget);
      expect(find.text('СООБЩЕНИЕ ОТ УПРАВЛЯЮЩЕЙ КОМПАНИИ'), findsOneWidget);
      expect(find.text('Ознакомлен / Понятно'), findsOneWidget);
      expect(find.text('ЛС 00103500100 · Иванов И.И.'), findsOneWidget);
    });
  });
}
