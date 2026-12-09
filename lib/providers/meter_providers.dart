/// Riverpod-провайдеры модуля приборов учёта (ИПУ / ОДПУ) и показаний.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/meter_models.dart';
import '../services/base_api_service.dart';
import '../services/meter_service.dart';

final meterServiceProvider = Provider<MeterService>((ref) {
  return MeterService(ref.watch(dioProvider));
});

final accountMetersProvider =
    FutureProvider.autoDispose.family<AccountMetersSummary, int>((ref, accountId) {
  return ref.watch(meterServiceProvider).getByAccount(accountId);
});

final meterStatsProvider = FutureProvider.autoDispose<MeterStatsModel>((ref) {
  return ref.watch(meterServiceProvider).getStats();
});

final meterSettingsProvider =
    FutureProvider.autoDispose<MeterSettingsModel>((ref) {
  return ref.watch(meterServiceProvider).getSettings();
});

final meterCatalogProvider =
    FutureProvider.autoDispose<Map<String, dynamic>>((ref) {
  return ref.watch(meterServiceProvider).getCatalog();
});
