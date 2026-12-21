import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../services/offline_cache_store.dart';
import '../services/permission_service.dart';
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import 'offline_accounts.dart';

final offlineBulkAccountsProvider = Provider<OfflineBulkAccounts>(
  (ref) => OfflineBulkAccounts(
    ref.watch(offlineCacheStoreProvider),
    ref.watch(offlineAccountsProvider),
    mayCreate: () =>
        ref.mounted && ref.read(permissionStateProvider).hasPermission(PermissionKey.accountCreate),
    canEditOffline: () => ref.mounted && ref.read(canEditOfflineProvider),
    offline: () => ref.read(isOfflineProvider),
  ),
);

/// Предпросмотр и запись используют один планировщик. Вторая проверка
/// помещений под транзакцией защищает от двойного нажатия и обновлений WS.
class OfflineBulkAccounts {
  final OfflineCacheStore store;
  final OfflineAccounts accounts;
  final bool Function() mayCreate;
  final bool Function() canEditOffline;
  final bool Function() offline;

  OfflineBulkAccounts(
    this.store,
    this.accounts, {
    required this.mayCreate,
    required this.canEditOffline,
    required this.offline,
  });

  static final _house = RegExp(
    r'(?:^|[\s,;])(?:д|дом|влд|домовладение)\.?\s*№?\s*(\d+[\wа-яё/-]*)',
    caseSensitive: false,
  );
  static final _trailing = RegExp(r'\d+[а-яёa-z]?', caseSensitive: false);
  static final _apt = RegExp(
    r'(?:^|[,\s])(?:кв(?:артира)?|пом(?:ещение)?|оф(?:ис)?)\.?\s*([^\s,;]*\d[^\s,;]*)\s*$',
    caseSensitive: false,
  );
  static final _prefix = RegExp(r'^(?:кв(?:артира)?\.?|пом(?:ещение)?\.?|оф(?:ис)?\.?|№|#)\s*');
  static final _tokens = RegExp(r'\{(house|apt|n|id|year|yy)(?::(\d{1,2}))?\}');

  static String _normalize(String value) {
    const latin = 'aceopxykmht', cyrillic = 'асеорхукмнт';
    var text = value
        .trim()
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceFirst(_prefix, '')
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAllMapped(RegExp('[$latin]'), (m) => cyrillic[latin.indexOf(m[0]!)]);
    if (RegExp(r'^\d+\.0$').hasMatch(text)) text = text.substring(0, text.length - 2);
    return text.replaceFirst(RegExp(r'^0+(?=\d)'), '').replaceFirst(RegExp(r'[.,;]+$'), '');
  }

  Future<Map<String, dynamic>> generate(
    Map<String, dynamic> request,
    Future<Map<String, dynamic>> Function() online,
  ) async {
    if (!offline()) {
      try {
        return await online();
      } catch (e) {
        // При потере ответа сервер уже мог создать счета.
        if (!wasNotDelivered(e)) rethrow;
      }
    }
    final preview = request['dry_run'] == true;
    if (!mayCreate() || !preview && !canEditOffline()) throw const OfflineWriteNotPermitted();
    return store.database.transaction(() async {
      if (await store.warmedAt('accounts') == null) {
        throw StateError('Для проверки повторов нужно сначала загрузить все лицевые счета.');
      }
      final ids = request['location_ids'] is List
          ? (request['location_ids'] as List).cast<int>().toSet()
          : {request['location_id'] as int};
      if (ids.isEmpty || ids.length > 500) throw ArgumentError('Выберите от 1 до 500 домов.');
      final houses = (await store.getSavedLocationsAsApiJson(ids: ids))
          .where((h) => ids.contains(h['id']) && h['is_off_balance'] != true)
          .toList();
      if (houses.length != ids.length) {
        throw StateError('Один из домов недоступен. Обновите список и проверьте выбор.');
      }
      final area = (request['area'] as num?)?.toDouble();
      final share = (request['payment_share'] as num?)?.toDouble() ?? 100.0;
      if (area != null && (!area.isFinite || area < 0) || !share.isFinite || share < 0 || share > 100) {
        throw ArgumentError('Проверьте площадь и долю внесения платы.');
      }
      final taken = <String>{};
      final occupied = <(int, String)>{};
      final existing = await store.database.customSelect(r'''
        SELECT parent_id, json_extract(body,'$.account_number') AS number,
          json_extract(body,'$.gis_premises_number') AS apartment, json_extract(body,'$.address') AS address
        FROM cached_records WHERE collection='account'
      ''').get();
      for (final row in existing) {
        final data = row.data;
        final loc = data['parent_id'];
        taken.add('${data['number'] ?? ''}'.trim().toLowerCase());
        if (loc is! int || !ids.contains(loc)) continue;
        final own = '${data['apartment'] ?? ''}'.trim();
        final apt = own.isNotEmpty ? own : _apt.firstMatch('${data['address']}')?[1] ?? '';
        occupied.add((loc, _normalize(apt)));
      }
      final warnings = <String>[];
      final planned = <(AccountCreate, String)>[];
      final summaries = <Map<String, dynamic>>[];
      final year = DateTime.now().year;
      for (final h in houses) {
        final id = h['id'] as int;
        final name = h['name'] as String;
        final house =
            _house.allMatches(name).lastOrNull?[1] ?? _trailing.allMatches(name).lastOrNull?[0] ?? '';
        final start = request['range_from'] as int? ?? 1;
        final end = request['range_to'] as int? ?? h['rooms'] as int? ?? 0;
        final explicit = request['apartments'] as List?;
        if (explicit == null &&
            (start < 1 ||
                end - start > 20000 ||
                request.containsKey('range_from') && (end < start || end - start > 2000))) {
          throw ArgumentError('Проверьте диапазон квартир.');
        }
        final apartments = explicit?.cast<String>() ?? [for (var n = start; n <= end; n++) '$n'];
        final before = planned.length;
        if (apartments.isEmpty) warnings.add('«$name» — не указаны квартиры.');
        for (final (index, apt) in apartments.indexed) {
          final normalized = _normalize(apt);
          if (normalized.isEmpty || !occupied.add((id, normalized))) {
            warnings.add('«$name», помещение $apt — счёт уже есть или номер не указан.');
            continue;
          }
          final values = {
            'house': house,
            'id': '$id',
            'apt': apt,
            'n': '${index + 1}',
            'year': '$year',
            'yy': '${year % 100}'.padLeft(2, '0'),
          };
          String render(String template) => template
              .replaceAllMapped(_tokens, (m) => values[m[1]]!.padLeft(int.tryParse(m[2] ?? '') ?? 0, '0'))
              .trim();
          final base = render(request['number_template'] as String);
          if (base.isEmpty) throw ArgumentError('Шаблон дал пустой номер лицевого счёта.');
          var number = base;
          if (taken.contains(number.toLowerCase())) {
            number = '$base-$id';
            var suffix = 2;
            while (taken.contains(number.toLowerCase())) {
              number = '$base-$id-${suffix++}';
            }
            warnings.add('«$name», помещение $apt — номер $base занят, новый номер $number.');
          }
          taken.add(number.toLowerCase());
          final jku = render(request['jku_template'] as String? ?? '');
          planned.add((
            AccountCreate(
              locationId: id,
              accountNumber: number,
              address: '$name, кв. $apt',
              jkuIdentifier: jku.isEmpty ? null : jku,
              status: 'Активный',
              area: area,
              gisPremisesNumber: apt,
              gisAccountType: request['account_type'] as String?,
              gisPremisesType: request['premises_type'] as String?,
              gisEntranceNumber: request['entrance_number'] as String?,
              gisPremisesCharacteristic: request['premises_characteristic'] as String?,
              gisPaymentShare: share,
            ),
            name,
          ));
          if (planned.length > 20000) throw ArgumentError('За раз можно создать до 20 000 счетов.');
        }
        final count = planned.length - before;
        summaries.add({
          'location_id': id,
          'name': name,
          'created': count,
          'skipped': apartments.length - count,
        });
      }
      if (!preview) {
        for (final (account, name) in planned) {
          await accounts.create(account, locationName: name);
        }
        if (!mayCreate() || !canEditOffline()) throw const OfflineWriteNotPermitted();
      }
      return <String, dynamic>{
        'dry_run': preview,
        'created': preview ? 0 : planned.length,
        'would_create': preview ? planned.length : 0,
        'skipped': summaries.fold<int>(0, (sum, h) => sum + (h['skipped'] as int)),
        'warnings': warnings.take(500).toList(),
        'warnings_total': warnings.length,
        'houses': summaries,
        'offline_queued': !preview && planned.isNotEmpty,
        'accounts': [
          for (final (a, _) in planned.take(200))
            {
              'account_number': a.accountNumber,
              'apartment': a.gisPremisesNumber,
              'jku': a.jkuIdentifier,
              'location_id': a.locationId,
            },
        ],
      };
    });
  }
}
