import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/accounts_mass_screen.dart';
import 'package:teploservice_flutter/services/accounts_bulk_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';
import 'package:universal_io/universal_io.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.accountDelete: true,
      PermissionKey.savedLocationDelete: true,
    },
  );
}

void main() {
  test(
    'Изменение Excel на диске после просмотра не меняет байты импорта',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/data.xlsx');
      await file.writeAsBytes([1, 2]);
      final saved = await AccountsBulkService.freezeUpload(
        UploadFile.fromPath(file.path),
      );
      await file.writeAsBytes([3, 4]);
      expect(saved.bytes, [1, 2]);
      expect(saved.path, isNull);
      expect(() => saved.bytes![0] = 0, throwsUnsupportedError);
      final mutable = Uint8List.fromList([7, 8]);
      final browser = await AccountsBulkService.freezeUpload(
        UploadFile(name: 'web.xlsx', bytes: mutable),
      );
      mutable.first = 0;
      expect(browser.bytes, [7, 8]);
    },
  );

  const candidates = '/api/v1/accounts/bulk-generate/candidates';
  const dedupe = '/api/v1/locations/dedupe';
  late FakeAdapter api;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = FakeAdapter()
      ..on(
        'GET',
        candidates,
        (_) => const FakeReply(200, {
          'houses': [
            {'id': 1, 'name': 'Дом 1', 'apartments': 5, 'accounts_count': 1},
          ],
        }),
      )
      ..on(
        'POST',
        dedupe,
        (req) => FakeReply(200, {
          'dry_run': req.queryParameters['dry_run'],
          'groups_total': 1,
          'would_remove': 1,
          'locations_before': 3,
          'locations_after': 2,
        }),
      );
  });
  Future<void> start(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 800);
    addTearDown(t.view.reset);
    final dio = fakeDio(api);
    addTearDown(dio.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(_Permissions.new),
        ],
        child: const MaterialApp(home: AccountsMassScreen()),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label) async {
    final f = find.text(label);
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
    'Занятые дубли остаются, после смены сеанса подтверждение недействительно',
    (t) async {
      addTearDown(() => TenantService.setOrganization(null));
      await start(t);
      await tap(t, 'Очистка');
      await tap(t, 'Убрать дубли из общей базы');
      expect(find.textContaining('Было 3 → Станет 2'), findsOneWidget);
      await TenantService.setOrganization(14);
      await t.pumpAndSettle();
      await tap(t, 'Убрать');
      expect(
        api.requests
            .where((r) => r.uri.path == dedupe)
            .single
            .queryParameters['dry_run'],
        true,
      );
      expect(find.textContaining('Сеанс изменился'), findsOneWidget);
    },
  );

  testWidgets('Ошибка 500 при загрузке домов показывает только код поддержки', (
    t,
  ) async {
    api.on(
      'GET',
      candidates,
      (_) => const FakeReply(500, {
        'request_id': 'ref-419',
        'detail': 'private SQL',
      }),
    );
    await start(t);
    expect(find.textContaining('ref-419'), findsOneWidget);
    expect(find.textContaining('private SQL'), findsNothing);
  });
}
