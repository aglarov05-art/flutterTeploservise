import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/services/organization_service.dart';
import 'package:teploservice_flutter/services/telemetry_service.dart';
import 'package:teploservice_flutter/services/whatsapp_broadcast_service.dart';

void main() {
  test(
    '11 общих форм передают версию исходной записи, ответ сохраняет новую версию',
    () async {
      const old = '2026-12-14T12:00:00.123456+03:00';
      const current = '2026-12-14T12:00:01.000001+03:00';
      final calls = <RequestOptions>[];
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (req, handler) {
              calls.add(req);
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: req,
                  data: {
                    'id': 3,
                    'updated_at': current,
                    'primary_phone': '+79990000000',
                  },
                ),
              );
            },
          ),
        );
      addTearDown(dio.close);
      final service = TelemetryService(dio, db);
      final wa = WhatsappBroadcastService(dio);
      final meters = MeterService(dio);
      final org = OrganizationService(dio);
      final config = await service.updateConfig(3, {}, ifUnmodifiedSince: old);
      final benchmark = await service.updateEfficiencyBenchmarks(
        3,
        const BoilerEfficiencyBenchmarkModel(),
        ifUnmodifiedSince: old,
      );
      final commissioning = await service.updateCommissioning(
        3,
        ifUnmodifiedSince: old,
      );
      final decision = await service.updateAppealTelemetryDecision(
        3,
        ifUnmodifiedSince: old,
      );
      final settings = await meters.updateSettings({}, ifUnmodifiedSince: old);
      final function = await org.updateCurrentFunction(
        OrganizationFunction.both,
        ifUnmodifiedSince: old,
      );
      final phone = await wa.updateAccountPhone(3, '', ifUnmodifiedSince: old);
      final extra = await wa.updateAccountExtraPhone(
        3,
        4,
        ifUnmodifiedSince: old,
      );
      final bot = await wa.updateBotSettings(
        botEnabled: true,
        ifUnmodifiedSince: old,
      );
      final group = await wa.updateGroupSettings(3, ifUnmodifiedSince: old);
      final dialog = await wa.updateDialogState(3, ifUnmodifiedSince: old);
      expect([
        config.updatedAt,
        commissioning.updatedAt,
        decision.updatedAt,
        settings.updatedAt,
        function.updatedAt,
        phone['updated_at'],
        extra.updatedAt,
        bot.updatedAt,
        group.updatedAt,
        dialog.updatedAt,
      ], everyElement(current));
      expect(benchmark.updatedAt, DateTime.parse(current));
      expect(calls.length, 11);
      expect(
        calls.map((r) => r.headers['If-Unmodified-Since']),
        everyElement(old),
      );
      expect(
        calls.skip(6).map((r) => r.headers['Idempotency-Key']).toSet(),
        hasLength(5),
      );
      await wa.updateAccountPhone(3, '');
      expect(calls.last.headers, isNot(contains('If-Unmodified-Since')));
      expect((await wa.accountPhonesSnapshot(3)).updatedAt, current);
    },
  );
}
