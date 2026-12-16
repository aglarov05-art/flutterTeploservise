import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/models/whatsapp_broadcast_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/account_dossier_360_screen.dart';
import 'package:teploservice_flutter/screens/account_form_screen.dart';
import 'package:teploservice_flutter/screens/accounts_list_screen.dart';
import 'package:teploservice_flutter/screens/gis_contact_transfer_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/gis_contact_transfer_service.dart';
import 'package:teploservice_flutter/services/offline_cache_interceptor.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/retry_interceptor.dart';
import 'package:teploservice_flutter/services/server_reachability_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/account_phone_dialog.dart';

const _rights = PermissionSnapshot(
  isLoaded: true,
  isAdmin: true,
  permissions: {
    PermissionKey.accountRead: true,
    PermissionKey.dataImport: true,
    PermissionKey.accountUpdate: true,
    PermissionKey.dataExport: true,
    PermissionKey.incidentRead: true,
  },
);

class _Api implements HttpClientAdapter {
  final ResponseBody Function(RequestOptions) respond;
  final requests = <RequestOptions>[];

  _Api(this.respond);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? body,
    Future<void>? cancel,
  ) async {
    requests.add(options);
    await body?.drain<void>();
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object data, [int status = 200]) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json; charset=utf-8'],
  },
);

const _applicant = 'Александрова-Николаевская Александра Константиновна';
const _phone = {
  'id': 8,
  'phone': '+79990000000',
  'label': 'Заявитель — $_applicant',
};
const _candidate = {..._phone, 'relation_type': 'gis_candidate'};
const _matchedPhone = {..._phone, 'relation_type': 'gis_owner_match'};
const _includeAccountsTitle = 'Добавить телефоны лицевых счетов';
const _autoConfirmTitle = 'Автоподтверждение по адресу и ФИО';
const _matchedTitle = 'ГИС ЖКХ · подтверждено по адресу и ФИО';

ResponseBody _report({
  bool applied = false,
  bool? legacy,
  int ready = 1,
  int? names,
  String? applicant,
  int? applicantCount,
  bool fromAccount = false,
  bool includeToken = true,
  bool autoConfirm = false,
  bool nameMatched = false,
  int existingMatches = 0,
  int? manualReview,
}) {
  final changes = ready + (names ?? 0) + existingMatches;
  final matched = existingMatches + (nameMatched ? (names ?? 0) : 0);
  return _json({
    'source_organization_id': 4,
    'legacy_file': ?legacy,
    'applied': applied,
    'preview_token': !applied && includeToken && changes > 0
        ? 'preview-1'
        : null,
    'total': 5 + changes,
    'ready': ready,
    'accounts': changes,
    'names_to_fill': ?names,
    if (names != null) 'names_filled': applied ? names : 0,
    if (autoConfirm) ...{
      'auto_confirm': true,
      'auto_confirmable': matched,
      'auto_confirmed': applied ? matched : 0,
      'confirmations_only': existingMatches,
      'manual_review': ?manualReview,
    },
    'added': applied ? ready : 0,
    'already_present': 2,
    'duplicates': 1,
    'unmatched': 1,
    'ambiguous': 1,
    'samples': [
      if (ready > 0)
        {
          'address': 'г. Тест, ул. Парковая, д. 1',
          'apartment': '2',
          'account_number': '009',
          'phone': '***12',
          'date': fromAccount ? '' : '2026-12-13',
          if (fromAccount) 'from_account': true,
          'applicant_fio': ?applicant,
          'applicant_count': ?applicantCount,
          if (names != null) 'name_only': false,
          if (autoConfirm) 'auto_confirmed': false,
        },
      if ((names ?? 0) > 0)
        {
          'address': 'г. Тест, ул. Полевая, д. 2',
          'apartment': '5',
          'account_number': '010',
          'phone': '***23',
          'applicant_fio': _applicant,
          'name_only': true,
          if (autoConfirm) 'auto_confirmed': nameMatched,
        },
      if (existingMatches > 0)
        {
          'address': 'г. Тест, ул. Луговая, д. 3',
          'apartment': '6',
          'account_number': '011',
          'phone': '***34',
          'applicant_fio': _applicant,
          'confirmation_only': true,
          'auto_confirmed': true,
        },
    ],
  });
}

Future<void> _open(
  WidgetTester tester,
  _Api api, {
  bool offline = false,
  PermissionSnapshot rights = _rights,
  VoidCallback? onApplied,
  Future<bool> Function(GisContactExport, String)? saveFile,
  PlatformFile? file,
  Widget? home,
}) async {
  final dio = Dio(BaseOptions(baseUrl: 'https://example.invalid/api/v1'))
    ..httpClientAdapter = api;
  if (home is AccountsListScreen) dio.transformer = SyncTransformer();
  await tester.binding.setSurfaceSize(
    home is AccountsListScreen ? const Size(1280, 900) : const Size(375, 812),
  );
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        currentOrganizationProvider.overrideWithBuild((_, _) => 7),
        permissionStateProvider.overrideWithBuild((_, _) => rights),
        currentUserProvider.overrideWith(
          (_) async => APIUserResponse(
            id: 1,
            username: 'admin',
            email: 'admin@example.invalid',
            lastName: 'Администратор',
            firstName: '',
            role: UserRole.admin,
            isActive: true,
            organizationId: 7,
            organizationName: 'УК Тест',
            createdAt: '2026-01-01T00:00:00Z',
          ),
        ),
        isOfflineProvider.overrideWithValue(offline),
        serverReachabilityProvider.overrideWithBuild(
          (_, _) => ServerReachability.reachable,
        ),
        syncActivityProvider.overrideWith((_) => const Stream.empty()),
        outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
        pendingCountsProvider.overrideWith(
          (_) => Stream.value(const PendingCounts()),
        ),
        themeControllerProvider.overrideWithBuild(
          (_, _) => ThemePreference.dark,
        ),
      ],
      child: MaterialApp(
        home:
            home ??
            GisContactTransferScreen(
              onApplied: onApplied,
              saveFile: saveFile ?? (_, _) async => fail('Unexpected save'),
              pickFile: () async =>
                  file ??
                  PlatformFile(
                    name: 'contacts.csv',
                    size: 4,
                    readStream: Stream.fromIterable([
                      [1, 2],
                      [3, 4],
                    ]),
                  ),
            ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _preview(WidgetTester tester, {bool autoConfirm = false}) async {
  await _tap(tester, find.text('Загрузка'));
  if (autoConfirm) {
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    await _tap(tester, find.text(_autoConfirmTitle));
    expect(find.textContaining('не заменяет согласие'), findsOneWidget);
    expect(
      find.textContaining('с этого номера в WhatsApp текущей организации'),
      findsOneWidget,
    );
  }
  await _tap(tester, find.byType(Checkbox));
  await _tap(tester, find.text('Выбрать и проверить файл'));
}

Widget _editorHome(AccountPhoneItem phone) => Consumer(
  builder: (context, ref, _) => Scaffold(
    body: TextButton(
      onPressed: () => showAccountExtraPhoneEditorDialog(
        context: context,
        ref: ref,
        accountId: 3,
        existing: phone,
      ),
      child: const Text('Изменить'),
    ),
  ),
);

void main() {
  test(
    'Обмен доступен только администраторам с правами на конкретную операцию',
    () {
      expect(_rights.copyWith(isAdmin: false).canTransferGisContacts, isFalse);
      expect(_rights.copyWith(isLoaded: false).canTransferGisContacts, isFalse);
      for (final key in _rights.permissions.keys) {
        final access = _rights.copyWith(
          permissions: {..._rights.permissions, key: false},
        );
        expect(
          access.canExportGisContacts,
          key == PermissionKey.dataImport || key == PermissionKey.accountUpdate,
        );
        expect(
          access.canImportGisContacts,
          key == PermissionKey.dataExport || key == PermissionKey.incidentRead,
        );
      }
    },
  );

  testWidgets('Раздел открывается из «Абоненты и льготы»', (tester) async {
    final api = _Api((_) => _report());
    await _open(
      tester,
      api,
      home: const SettingsScreen(standaloneCategoryId: 'subscribers'),
    );
    await _tap(tester, find.text('Телефоны из ГИС ЖКХ'));
    expect(find.byType(GisContactTransferScreen), findsOneWidget);
    expect(api.requests, isEmpty);
  });

  testWidgets(
    'Матрица прав не разрешает обмен сотруднику без роли администратора',
    (tester) async {
      final api = _Api((_) => _report());
      await _open(
        tester,
        api,
        rights: _rights.copyWith(isAdmin: false),
        home: const SettingsScreen(standaloneCategoryId: 'subscribers'),
      );
      expect(find.text('Телефоны из ГИС ЖКХ'), findsNothing);
      expect(api.requests, isEmpty);
    },
  );

  for (final extension in ['csv', 'zip']) {
    testWidgets('Выгрузка $extension только после подтверждения', (
      tester,
    ) async {
      final bytes = extension == 'csv'
          ? utf8.encode(
              '\ufeffТелефон;ФИО заявителя\r\n79990000000;$_applicant\r\n',
            )
          : [80, 75, 3, 4];
      final api = _Api(
        (_) => ResponseBody.fromBytes(
          bytes,
          200,
          headers: {
            'x-export-exported': ['354'],
          },
        ),
      );
      GisContactExport? received;
      String? fileName;
      await _open(
        tester,
        api,
        saveFile: (file, name) async {
          received = file;
          fileName = name;
          return true;
        },
      );
      expect(
        find.textContaining('В CSV v2 рядом с телефоном указано ФИО заявителя'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Только телефоны из обращений'),
        findsOneWidget,
      );
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      await _tap(tester, find.text('Скачать файл'));
      expect(api.requests, isEmpty);
      await _tap(tester, find.byType(Checkbox));
      await _tap(tester, find.text('Скачать файл'));
      final request = api.requests.single;
      expect(request.path, '/gis/appeals/contacts/export');
      expect(request.queryParameters, {'authorized': true});
      expect(request.method, 'POST');
      expect(request.extra[offlineNoStoreExtraKey], isTrue);
      expect(received?.bytes, bytes);
      expect(received?.count, 354);
      expect(received?.accountRows, isNull);
      expect(fileName, endsWith('.$extension'));
      expect(find.textContaining('Файл сохранён'), findsOneWidget);
    });

    testWidgets(
      'Выгрузка с лицевыми счетами в $extension требует нового подтверждения',
      (tester) async {
        final bytes = extension == 'csv'
            ? utf8.encode('\ufeffТелефон;Источник\r\n79990000000;ЛС\r\n')
            : [80, 75, 3, 4];
        final added = extension == 'csv' ? 21 : 0;
        final total = 3 + added;
        final api = _Api(
          (_) => ResponseBody.fromBytes(
            bytes,
            200,
            headers: {
              'x-export-exported': [total.toString()],
              'x-export-account-rows': [added.toString()],
            },
          ),
        );
        GisContactExport? received;
        await _open(
          tester,
          api,
          saveFile: (file, name) async {
            received = file;
            return true;
          },
        );
        await _tap(tester, find.byType(Checkbox));
        await _tap(tester, find.text(_includeAccountsTitle));
        expect(find.textContaining('В CSV v3'), findsOneWidget);
        expect(find.textContaining('«Источник»'), findsOneWidget);
        expect(
          find.textContaining('проверить эти номера вручную'),
          findsOneWidget,
        );
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
        await _tap(tester, find.text('Скачать файл'));
        expect(api.requests, isEmpty);
        await _tap(tester, find.byType(Checkbox));
        await _tap(tester, find.text('Скачать файл'));
        final request = api.requests.single;
        expect(request.path, '/gis/appeals/contacts/export');
        expect(request.method, 'POST');
        expect(request.queryParameters, {
          'authorized': true,
          'include_accounts': true,
        });
        expect(request.extra[offlineNoStoreExtraKey], isTrue);
        expect(received?.bytes, bytes);
        expect(received?.extension, extension);
        expect(received?.count, total);
        expect(received?.accountRows, added);
        expect(find.textContaining('всего строк $total'), findsOneWidget);
        expect(
          find.textContaining('добавлено из лицевых счетов $added'),
          findsOneWidget,
        );
        await _tap(tester, find.text(_includeAccountsTitle));
        expect(find.textContaining('Файл сохранён'), findsNothing);
      },
    );
  }

  testWidgets('Старый сервер вернул только обращения — файл не сохраняется', (
    tester,
  ) async {
    final api = _Api(
      (_) => ResponseBody.fromBytes(
        utf8.encode('\ufeffТелефон;ФИО заявителя\r\n'),
        200,
        headers: {
          'x-export-exported': ['3'],
        },
      ),
    );
    var saves = 0;
    await _open(
      tester,
      api,
      saveFile: (_, _) async {
        saves++;
        return true;
      },
    );
    await _tap(tester, find.text(_includeAccountsTitle));
    await _tap(tester, find.byType(Checkbox));
    await _tap(tester, find.text('Скачать файл'));
    expect(api.requests.single.queryParameters['include_accounts'], true);
    expect(saves, 0);
    expect(find.textContaining('Обновите сервер'), findsOneWidget);
    await _tap(tester, find.text(_includeAccountsTitle));
    expect(find.textContaining('Обновите сервер'), findsNothing);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
  });

  testWidgets(
    'Нет телефонов для экспорта — видна причина из JSON вместо сохранения файла',
    (tester) async {
      final api = _Api(
        (_) => _json({'detail': 'Нет подходящих обращений'}, 400),
      );
      await _open(tester, api);
      await _tap(tester, find.byType(Checkbox));
      await _tap(tester, find.text('Скачать файл'));
      expect(find.text('Нет подходящих обращений'), findsOneWidget);
    },
  );

  testWidgets('В примере для телефона из лицевого счёта виден источник', (
    tester,
  ) async {
    final api = _Api((_) => _report(fromAccount: true));
    await _open(tester, api);
    await _preview(tester);
    expect(find.text('Телефон из лицевого счёта'), findsOneWidget);
    expect(find.text('ФИО заявителя не указано'), findsNothing);
  });

  testWidgets(
    'Проверка предшествует записи, подтверждение отправляет тот же файл и токен',
    (tester) async {
      var refresh = 0;
      final api = _Api((request) {
        final fields = Map.fromEntries((request.data as FormData).fields);
        return _report(applied: fields['preview_token'] != null);
      });
      await _open(tester, api, onApplied: () => refresh++);
      await _preview(tester);
      expect(api.requests, hasLength(1));
      expect(refresh, 0);
      expect(find.text('УК Тест №7'), findsOneWidget);
      expect(find.textContaining('организация №4'), findsOneWidget);
      expect(find.textContaining('кв. 2'), findsOneWidget);
      // Ответ v1 без новых полей.
      expect(find.text('ФИО заявителя не указано'), findsOneWidget);
      expect(
        find.textContaining('Л/С 009 · ***12 · 13.12.2026'),
        findsOneWidget,
      );
      expect(find.text('Неоднозначные совпадения'), findsOneWidget);
      await _tap(tester, find.text('Добавить номера (1)'));
      expect(api.requests, hasLength(2));
      for (final (index, request) in api.requests.indexed) {
        expect(request.path, '/gis/appeals/contacts/import');
        expect(request.method, 'POST');
        expect(request.extra[offlineNoStoreExtraKey], isTrue);
        expect(request.extra[offlineBypassExtraKey], isTrue);
        expect(request.extra[retrySkipExtraKey], isTrue);
        final body = request.data as FormData;
        expect(Map.fromEntries(body.fields), {
          'authorized': 'true',
          if (index == 1) 'preview_token': 'preview-1',
        });
        expect(body.files.single.value.filename, 'contacts.csv');
        final part = body.files.single.value.clone();
        expect(await part.finalize().expand((chunk) => chunk).toList(), [
          1,
          2,
          3,
          4,
        ]);
      }
      expect(refresh, 1);
      expect(find.text('Перенос завершён'), findsOneWidget);
      expect(
        find.textContaining('«Лицевые счета» → «Проверить телефоны ГИС»'),
        findsOneWidget,
      );
      expect(find.textContaining('Добавить номера'), findsNothing);
    },
  );

  testWidgets(
    'CSV v2 сохраняет ФИО у перенесённого номера даже без новых телефонов',
    (tester) async {
      final api = _Api((request) {
        final fields = Map.fromEntries((request.data as FormData).fields);
        return _report(
          applied: fields['preview_token'] != null,
          ready: 0,
          names: 1,
        );
      });
      var changes = 0;
      await _open(tester, api, onApplied: () => changes++);
      await _preview(tester);
      expect(find.text('Заявитель — $_applicant'), findsOneWidget);
      expect(find.text('Добавится только ФИО'), findsOneWidget);
      expect(find.text('ФИО для имеющихся номеров'), findsOneWidget);
      expect(
        find.textContaining('ФИО владельца счёта не меняется'),
        findsOneWidget,
      );
      expect(find.textContaining('Добавлять нечего'), findsNothing);
      expect(changes, 0);
      await _tap(tester, find.text('Дополнить ФИО (1)'));
      expect(changes, 1);
      expect(api.requests, hasLength(2));
      expect(
        Map.fromEntries(
          (api.requests.last.data as FormData).fields,
        )['preview_token'],
        'preview-1',
      );
      expect(find.text('ФИО добавлено к имеющимся номерам'), findsOneWidget);
      expect(find.text('Перенос завершён'), findsOneWidget);
      expect(find.textContaining('Дополнить ФИО'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Пустое ФИО в v2 не препятствует добавлению номера вместе с обновлением других контактов',
    (tester) async {
      final api = _Api(
        (request) => _report(
          applied: (request.data as FormData).fields.length > 1,
          names: 1,
          applicant: '  ',
        ),
      );
      await _open(tester, api);
      await _preview(tester);
      expect(find.text('ФИО заявителя не указано'), findsOneWidget);
      expect(find.text('Заявитель — $_applicant'), findsOneWidget);
      await _tap(tester, find.text('Добавить номера и дополнить ФИО'));
      expect(find.text('Добавлено номеров'), findsOneWidget);
      expect(find.text('ФИО добавлено к имеющимся номерам'), findsOneWidget);
    },
  );

  testWidgets(
    'Повторная загрузка может изменить только статус уже перенесённых телефонов',
    (tester) async {
      final api = _Api((request) {
        final fields = Map.fromEntries((request.data as FormData).fields);
        return _report(
          applied: fields['preview_token'] != null,
          ready: 0,
          existingMatches: 1,
          autoConfirm: true,
        );
      });
      var changes = 0;
      await _open(tester, api, onApplied: () => changes++);
      expect(find.text(_autoConfirmTitle), findsNothing);
      await _preview(tester, autoConfirm: true);
      expect(changes, 0);
      expect(find.text('Изменится только статус'), findsOneWidget);
      expect(find.text('Совпали адрес и полное ФИО'), findsOneWidget);
      expect(find.text('Из них только смена статуса'), findsOneWidget);
      expect(find.text('Будут подтверждены автоматически'), findsOneWidget);
      expect(
        find.textContaining('не даёт доступа к личному кабинету или боту'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          '«Согласен на рассылку» или «Согласна на рассылку»',
        ),
        findsOneWidget,
      );
      expect(find.text(_autoConfirmTitle), findsNothing);
      await _tap(tester, find.text('Подтвердить по адресу и ФИО (1)'));
      expect(changes, 1);
      expect(api.requests, hasLength(2));
      for (final (index, request) in api.requests.indexed) {
        expect(Map.fromEntries((request.data as FormData).fields), {
          'authorized': 'true',
          'auto_confirm': 'true',
          if (index == 1) 'preview_token': 'preview-1',
        });
      }
      expect(find.text('Подтверждено автоматически'), findsOneWidget);
      expect(find.textContaining('«Стоп» имеет приоритет'), findsOneWidget);
      expect(find.textContaining('исключены из очереди'), findsOneWidget);
      expect(find.textContaining('«Проверить телефоны ГИС»'), findsNothing);
      await _tap(tester, find.text('Проверить другой файл'));
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
    },
  );

  testWidgets(
    'Дополнение ФИО с совпадением и новый номер без совпадения разделены в отчёте',
    (tester) async {
      final api = _Api(
        (request) => _report(
          applied:
              Map.fromEntries(
                (request.data as FormData).fields,
              )['preview_token'] !=
              null,
          names: 1,
          nameMatched: true,
          autoConfirm: true,
        ),
      );
      await _open(tester, api);
      await _preview(tester, autoConfirm: true);
      expect(find.text('ФИО будет дополнено'), findsOneWidget);
      expect(find.text('Совпали адрес и полное ФИО'), findsOneWidget);
      expect(find.text('Нужна ручная проверка'), findsOneWidget);
      await _tap(tester, find.text('Сохранить и подтвердить совпадения'));
      expect(find.text('Подтверждено автоматически'), findsOneWidget);
      expect(find.text('ФИО добавлено к имеющимся номерам'), findsOneWidget);
      expect(find.textContaining('«Проверить телефоны ГИС»'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('На старом сервере нельзя сохранить файл с автоподтверждением', (
    tester,
  ) async {
    final api = _Api((_) => _report());
    await _open(tester, api);
    await _preview(tester, autoConfirm: true);
    expect(
      find.textContaining('Сервер не поддерживает автоподтверждение'),
      findsOneWidget,
    );
    expect(find.text('Предпросмотр'), findsNothing);
    expect(api.requests, hasLength(1));
    await _tap(tester, find.text(_autoConfirmTitle));
    await _tap(tester, find.text('Выбрать и проверить файл'));
    expect(Map.fromEntries((api.requests.last.data as FormData).fields), {
      'authorized': 'true',
    });
    expect(find.text('Добавить номера (1)'), findsOneWidget);
  });

  testWidgets(
    'При повторной загрузке видны оставшиеся на проверке номера даже без изменений',
    (tester) async {
      final api = _Api(
        (_) => _report(ready: 0, autoConfirm: true, manualReview: 2),
      );
      await _open(tester, api);
      await _preview(tester, autoConfirm: true);
      expect(find.textContaining('Счета не изменены'), findsOneWidget);
      expect(find.textContaining('«Проверить телефоны ГИС»'), findsOneWidget);
      final reviewRow = find.ancestor(
        of: find.text('Для ручной проверки'),
        matching: find.byType(Row),
      );
      expect(
        find.descendant(of: reviewRow, matching: find.text('2')),
        findsOneWidget,
      );
      expect(find.text('Проверить другой файл'), findsOneWidget);
      expect(api.requests, hasLength(1));
    },
  );

  testWidgets('Старый файл без имён можно заменить свежей выгрузкой', (
    tester,
  ) async {
    final api = _Api((_) => _report(legacy: true, ready: 0));
    await _open(tester, api);
    await _preview(tester);
    expect(find.textContaining('В старой выгрузке нет ФИО'), findsOneWidget);
    expect(find.text('Проверить другой файл'), findsOneWidget);
  });

  testWidgets('Общий номер показывает обоих заявителей', (tester) async {
    const names = 'Тестов Иван / Тестова Анна';
    final api = _Api((_) => _report(applicant: names, applicantCount: 2));
    await _open(tester, api);
    await _preview(tester);
    expect(find.text('Заявители — $names'), findsOneWidget);
    expect(find.text('Добавить номера (1)'), findsOneWidget);
  });

  testWidgets('Без токена нельзя применить даже одно дополнение ФИО', (
    tester,
  ) async {
    final api = _Api((_) => _report(ready: 0, names: 1, includeToken: false));
    await _open(tester, api);
    await _preview(tester);
    expect(find.textContaining('Дополнить ФИО'), findsNothing);
    expect(find.textContaining('некорректный ответ'), findsOneWidget);
    expect(api.requests, hasLength(1));
  });

  testWidgets(
    'Досье показывает длинное ФИО заявителя отдельно от владельца счёта',
    (tester) async {
      final api = _Api(
        (_) => _json({
          'account': {
            'id': 7,
            'account_number': '007',
            'fio': 'Владелец счёта',
            'extra_phones': [_candidate],
          },
        }),
      );
      await _open(
        tester,
        api,
        home: const AccountDossier360Screen(accountId: 7),
      );
      expect(find.text('Владелец счёта'), findsOneWidget);
      expect(find.textContaining('Заявитель — $_applicant'), findsOneWidget);
      expect(find.text(gisApplicantPhoneHint), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Досье показывает совпадение с собственником без запроса ручной проверки',
    (tester) async {
      final api = _Api(
        (_) => _json({
          'account': {
            'id': 7,
            'account_number': '007',
            'fio': _applicant,
            'extra_phones': [
              {..._matchedPhone, 'wa_opted_in': true, 'wa_unsubscribed': true},
            ],
          },
        }),
      );
      await _open(
        tester,
        api,
        home: const AccountDossier360Screen(accountId: 7),
      );
      expect(find.textContaining(_matchedTitle), findsOneWidget);
      expect(find.text(gisApplicantPhoneHint), findsNothing);
      expect(find.text(gisOwnerMatchHint), findsOneWidget);
      expect(find.text('WhatsApp · отписка'), findsOneWidget);
      expect(find.text('WhatsApp · есть согласие'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'В карточке счёта подпись с ФИО заявителя целиком видна при узком экране',
    (tester) async {
      final api = _Api(
        (request) => _json(
          request.path.endsWith('/phones')
              ? {
                  'items': [
                    _candidate,
                    {
                      ..._matchedPhone,
                      'id': 9,
                      'phone': '+79990000001',
                      'label': 'Заявитель — Тестов Алексей Сергеевич',
                      'wa_opted_in': false,
                      'wa_unsubscribed': false,
                    },
                  ],
                }
              : [],
        ),
      );
      await _open(
        tester,
        api,
        home: AccountFormScreen(
          locationId: 1,
          account: AccountResponse(
            id: 7,
            accountNumber: '007',
            fio: 'Владелец счёта',
            createdAt: '2026-01-01T00:00:00Z',
          ),
        ),
      );
      final label = find.textContaining('Заявитель — $_applicant');
      await tester.scrollUntilVisible(
        label,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(label).overflow, TextOverflow.visible);
      expect(find.text(gisApplicantPhoneHint), findsOneWidget);
      expect(find.text(gisOwnerMatchHint), findsOneWidget);
      expect(find.text('WhatsApp · нет согласия'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Фильтр по ГИС считает счета и совместим с поиском и другими фильтрами',
    (tester) async {
      final api = _Api(
        (_) => _json([
          {
            'id': 1,
            'fio': 'Первый',
            'gis_candidate_phones_count': 3,
            'has_court_decision': true,
          },
          {'id': 2, 'fio': 'Второй', 'gis_candidate_phones_count': 1},
          {'id': 3, 'fio': 'Третий', 'has_court_decision': true},
        ]),
      );
      await _open(tester, api, home: const AccountsListScreen());
      await _tap(tester, find.text('Проверить телефоны ГИС · 2'));
      expect(find.text('Первый'), findsOneWidget);
      expect(find.text('Второй'), findsOneWidget);
      expect(find.text('Третий'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('accounts_filter_court_decision')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Первый'), findsOneWidget);
      expect(find.text('Второй'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Третий');
      await tester.pumpAndSettle();
      expect(find.text('Лицевые счета не найдены'), findsOneWidget);
      await _tap(tester, find.text('Проверить телефоны ГИС · 0'));
      expect(find.textContaining('Проверить телефоны ГИС'), findsNothing);
      expect(find.text('Третий'), findsNWidgets(2));
      expect(api.requests, hasLength(1));
    },
  );

  testWidgets(
    'За первой страницей фильтр загружает все страницы совпадений с сервера',
    (tester) async {
      final api = _Api((request) {
        final query = request.queryParameters;
        if (query['only_gis_candidates'] != true) {
          return _json(
            List.generate(10000, (i) => {'id': i + 1, 'fio': 'Общий список'}),
          );
        }
        if (query['skip'] == 0) {
          return _json(
            List.generate(
              10000,
              (i) => {'id': 10001 + i, 'gis_candidate_phones_count': 1},
            ),
          );
        }
        return _json([
          {'id': 20001, 'fio': 'Последний', 'gis_candidate_phones_count': 1},
        ]);
      });
      await _open(tester, api, home: const AccountsListScreen());
      await _tap(tester, find.text('Проверить телефоны ГИС'));
      expect(api.requests.map((r) => r.queryParameters['skip']), [
        null,
        0,
        10000,
      ]);
      for (final page in api.requests.skip(1)) {
        expect(page.queryParameters['only_gis_candidates'], true);
        expect(page.queryParameters['limit'], 10000);
        expect(page.extra[offlineNoStoreExtraKey], isTrue);
        expect(page.extra[offlineBypassExtraKey], isTrue);
      }
      await tester.enterText(find.byType(TextField), 'Послед');
      await tester.pumpAndSettle();
      expect(find.text('Последний'), findsOneWidget);
      await _tap(tester, find.text('Проверить телефоны ГИС'));
      expect(
        api.requests.last.queryParameters.containsKey('only_gis_candidates'),
        isFalse,
      );
      expect(find.text('Последний'), findsNothing);
    },
  );

  testWidgets(
    'Для полной страницы в автономном режиме не подмешиваются данные сервера',
    (tester) async {
      final api = _Api(
        (_) => _json(List.generate(10000, (i) => {'id': i + 1})),
      );
      await _open(tester, api, offline: true, home: const AccountsListScreen());
      await _tap(tester, find.text('Проверить телефоны ГИС'));
      expect(api.requests, hasLength(1));
      expect(find.textContaining('подключитесь к серверу'), findsOneWidget);
    },
  );

  testWidgets('Без подходящих номеров запись недоступна', (tester) async {
    final api = _Api((_) => _report(ready: 0));
    await _open(tester, api);
    await _preview(tester);
    expect(find.textContaining('Добавлять нечего'), findsOneWidget);
    expect(find.textContaining('Добавить номера'), findsNothing);
  });

  testWidgets('Смена организации скрывает предпросмотр и блокирует запись', (
    tester,
  ) async {
    final api = _Api((_) => _report());
    await _open(tester, api);
    await _preview(tester);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(GisContactTransferScreen)),
      listen: false,
    );
    scope.read(currentOrganizationProvider.notifier).set(10);
    await tester.pumpAndSettle();
    expect(find.textContaining('кв. 2'), findsNothing);
    expect(find.text('Обмен недоступен'), findsOneWidget);
    expect(api.requests, hasLength(1));
  });

  testWidgets(
    'Файл не отправляется в новую организацию при смене во время выбора',
    (tester) async {
      final api = _Api((_) => _report());
      final picker = Completer<PlatformFile?>();
      await _open(
        tester,
        api,
        home: GisContactTransferScreen(pickFile: () => picker.future),
      );
      await _tap(tester, find.text('Загрузка'));
      await _tap(tester, find.byType(Checkbox));
      await tester.tap(find.text('Выбрать и проверить файл'));
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(GisContactTransferScreen)),
        listen: false,
      );
      scope.read(currentOrganizationProvider.notifier).set(8);
      picker.complete(
        PlatformFile(name: 'data.csv', size: 3, bytes: utf8.encode('csv')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Обмен недоступен'), findsOneWidget);
      expect(api.requests, isEmpty);
    },
  );

  testWidgets('После 409 устаревшее подтверждение сбрасывается', (
    tester,
  ) async {
    final api = _Api((options) {
      final data = options.data as FormData;
      return data.fields.length == 1 ? _report() : _json({}, 409);
    });
    await _open(tester, api);
    await _preview(tester);
    await _tap(tester, find.text('Добавить номера (1)'));
    expect(find.textContaining('Выберите файл заново'), findsOneWidget);
    expect(find.textContaining('Добавить номера'), findsNothing);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
  });

  testWidgets('Нет отложенной отправки без сети', (tester) async {
    final api = _Api((_) => _report());
    await _open(tester, api, offline: true);
    expect(find.textContaining('подключение к серверу'), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull);
    expect(api.requests, isEmpty);
  });

  testWidgets('Файл больше 60 МБ отклоняется до чтения и отправки', (
    tester,
  ) async {
    final api = _Api((_) => _report());
    await _open(
      tester,
      api,
      file: PlatformFile(
        name: 'contacts.zip',
        size: GisContactTransferService.maxFileBytes + 1,
      ),
    );
    await _preview(tester);
    expect(
      find.textContaining('непустой файл размером до 60 МБ'),
      findsOneWidget,
    );
    expect(api.requests, isEmpty);
  });

  testWidgets('Редактирование комментария не подтверждает номер из ГИС', (
    tester,
  ) async {
    final data = {
      'id': 7,
      'phone': '+79990000000',
      'relation_type': 'gis_candidate',
    };
    final candidate = AccountPhoneItem.fromJson(data);
    expect(candidate.displayTitle, 'ГИС ЖКХ · не подтверждён');
    final api = _Api((_) => _json(data));
    await _open(tester, api, home: _editorHome(candidate));
    await _tap(tester, find.text('Изменить'));
    expect(
      find.textContaining('Проверьте, кому он принадлежит'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField).last, 'Проверить при звонке');
    await _tap(tester, find.text('Сохранить'));
    final patch = api.requests.single.data as Map;
    expect(patch['note'], 'Проверить при звонке');
    expect(patch['relation_type'], isNull);
    expect(patch['is_primary'], isFalse);
    await _tap(tester, find.text('Изменить'));
    await _tap(tester, find.text('Собственник'));
    await _tap(tester, find.text('Подтвердить номер'));
    expect((api.requests.last.data as Map)['relation_type'], 'owner');
  });

  testWidgets(
    'У совпавшего контакта правка подписи не меняет роль, а правка цифр возвращает на проверку',
    (tester) async {
      final phone = AccountPhoneItem.fromJson(_matchedPhone);
      expect(phone.isGisOwnerMatch, isTrue);
      expect(phone.isGisCandidate, isFalse);
      expect(phone.relationLabel, _matchedTitle);
      expect(phone.gisWhatsappStatus, isNull);
      final api = _Api((_) => _json(_matchedPhone));
      await _open(tester, api, home: _editorHome(phone));
      await _tap(tester, find.text('Изменить'));
      expect(find.text(_matchedTitle), findsOneWidget);
      expect(find.text('По адресу и ФИО'), findsOneWidget);
      expect(
        find.textContaining('Повторное согласие не отменяет отписку'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('extra_phone_label_input')),
        'Новая подпись',
      );
      await _tap(tester, find.text('Сохранить'));
      final patch = api.requests.single.data as Map;
      expect(patch['label'], 'Новая подпись');
      expect(patch.containsKey('relation_type'), isFalse);
      expect(patch.containsKey('wa_opted_in'), isFalse);
      expect(patch['is_primary'], isFalse);

      await _tap(tester, find.text('Изменить'));
      await tester.enterText(
        find.byKey(const Key('extra_phone_number_input')),
        '+79990000001',
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('вернётся в очередь ручной проверки'),
        findsOneWidget,
      );
      expect(find.text('Не подтверждён'), findsOneWidget);
      await _tap(tester, find.text('Сохранить'));
      final patchPhone = api.requests.last.data as Map;
      expect(patchPhone.containsKey('relation_type'), isFalse);
      expect(patchPhone['is_primary'], isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Смена роли и назначение основным подтверждают совпавший номер вручную',
    (tester) async {
      final api = _Api((_) => _json(_matchedPhone));
      await _open(
        tester,
        api,
        home: _editorHome(AccountPhoneItem.fromJson(_matchedPhone)),
      );
      await _tap(tester, find.text('Изменить'));
      await _tap(tester, find.text('Собственник'));
      await _tap(tester, find.text('Подтвердить вручную'));
      expect((api.requests.single.data as Map)['relation_type'], 'owner');

      await _tap(tester, find.text('Изменить'));
      await _tap(tester, find.text('Сделать основным номером Л/С'));
      await _tap(tester, find.text('Подтвердить вручную'));
      final patch = api.requests.last.data as Map;
      expect(patch['is_primary'], isTrue);
      expect(patch.containsKey('relation_type'), isFalse);
    },
  );
}
