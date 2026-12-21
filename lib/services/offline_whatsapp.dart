import '../utils/address_search_helper.dart';
import 'offline_cache_store.dart';

typedef _Row = Map<String, dynamic>;
typedef _Query = Map<String, String>;

/// Снимки сообщений доступны только для чтения. Решение о рассылке требует
/// свежих телефонов, согласий и сумм, поэтому не проходит через этот класс.
class OfflineWhatsapp {
  static final _detail = RegExp(r'^/whatsapp/(dialogs|campaigns)/(\d+)$');
  static bool supports(String path) =>
      const {
        '/whatsapp/recipients',
        '/whatsapp/monthly-report',
        '/whatsapp/dialogs',
      }.contains(path) ||
      _detail.hasMatch(path);

  static int _number(Object? x) => int.tryParse('$x') ?? 0;
  static int _cents(Object? x) => ((double.tryParse('$x') ?? 0) * 100).round();
  static String _phone(Object? phone) {
    final value = '$phone'.replaceAll(RegExp(r'\D'), '');
    return switch (value.length) {
      10 => '7$value',
      11 when value.startsWith('8') => '7${value.substring(1)}',
      _ => value,
    };
  }

  static List<_Row> _slice(List<_Row> rows, _Query q) => rows
      .skip(_number(q['skip']).clamp(0, rows.length))
      .take((int.tryParse(q['limit'] ?? '') ?? 100).clamp(0, rows.length))
      .toList();

  static Future<bool> _complete(OfflineCacheStore store, String name) async =>
      await store.warmedAt(OfflineCacheStore.warmSection(name)!) != null;

  static Future<Object?> resolve(
    OfflineCacheStore store,
    String path,
    Map<String, String> query,
  ) async {
    if (path == '/whatsapp/dialogs') return _dialogs(store, query);
    final match = _detail.firstMatch(path);
    if (match != null) {
      final id = match[2]!;
      final dialog = match[1] == 'dialogs';
      final row = await store.getRecord(
        dialog
            ? OfflineCollections.whatsappConversation
            : OfflineCollections.whatsappCampaign,
        id,
      );
      if (row == null) return null;
      if (dialog) {
        if (!await _complete(store, OfflineCollections.whatsappMessage)) {
          return null;
        }
        final messages = await store.getRecords(
          OfflineCollections.whatsappMessage,
          parentId: int.parse(id),
        );
        messages.sort((a, b) => _number(a['id']).compareTo(_number(b['id'])));
        return <String, dynamic>{...row, 'messages': messages};
      }
      if (!await _complete(store, OfflineCollections.whatsappDelivery) ||
          !await _complete(store, OfflineCollections.whatsappEvent)) {
        return null;
      }
      final deliveries = await store.getRecords(
        OfflineCollections.whatsappDelivery,
        parentId: int.parse(id),
      );
      final events = await store.getRecords(
        OfflineCollections.whatsappEvent,
        parentId: int.parse(id),
      );
      events.sort((a, b) => _number(b['id']).compareTo(_number(a['id'])));
      final filter = query['status_filter'];
      if (filter != null && filter != 'all') {
        deliveries.removeWhere((r) => r['status'] != filter);
      }
      deliveries.sort((a, b) => _number(a['id']).compareTo(_number(b['id'])));
      return <String, dynamic>{
        ...row,
        'recipients': _slice(deliveries, query),
        'recipients_total': deliveries.length,
        'events': events,
      };
    }
    if (!await _complete(store, OfflineCollections.whatsappDirectory) ||
        !await _complete(store, OfflineCollections.whatsappDelivery) ||
        !await _complete(store, OfflineCollections.whatsappCampaign)) {
      return null;
    }
    // Каталог рассчитан сервером по последнему ПД. Для выбора конкретного
    // периода можно использовать только точный ранее загруженный ответ.
    if (query['period_date']?.isNotEmpty == true) return null;
    return _recipients(store, query, monthly: path.endsWith('/monthly-report'));
  }

  static bool _matches(_Row row, String? search, List<String> fields) {
    final term = search?.trim().toLowerCase() ?? '';
    if (term.isEmpty) return true;
    return fields.any(
      (field) => (row[field]?.toString() ?? '').toLowerCase().contains(term),
    );
  }

  static Future<_Row?> _dialogs(OfflineCacheStore store, _Query q) async {
    if (!await _complete(store, OfflineCollections.whatsappConversation)) {
      return null;
    }
    final rows = await store.getRecords(
      OfflineCollections.whatsappConversation,
    );
    final unknown = rows.where((r) => r['account_id'] == null).length;
    if (q['residents_only'] == 'true') {
      rows.removeWhere((r) => r['account_id'] == null);
    }
    bool matches(_Row r, String? choice) => switch (choice) {
      'active' => r['state'] != 'closed',
      'closed' => r['state'] == 'closed',
      'needs_operator' => r['state'] != 'closed' && r['needs_operator'] == true,
      'owner_phone' =>
        r['extracted_owner_phone'] != null && r['owner_phone_applied'] != true,
      'unread' => _number(r['unread_count']) > 0,
      'bot_active' =>
        r['bot_paused'] != true &&
            const {
              'bot_active',
              'collecting_dossier',
              'awaiting_owner_confirm',
              'awaiting_no_clarification',
              'awaiting_owner_phone',
            }.contains(r['state']),
      _ => true,
    };
    int count(String choice) => rows.where((r) => matches(r, choice)).length;
    final summary = <String, dynamic>{
      'total_dialogs': rows.length,
      'active_dialogs_count': count('active'),
      'closed_dialogs_count': count('closed'),
      'non_residents_count': unknown,
      'needs_operator_count': count('needs_operator'),
      'owner_phones_pending_count': count('owner_phone'),
      'bot_active_count': count('bot_active'),
      'total_unread_count': rows
          .where((r) => r['state'] != 'closed')
          .fold<int>(0, (total, r) => total + _number(r['unread_count'])),
    };
    // Поиск с учётом написания адреса доступен только в журнале диалогов.
    // Состав получателей рассылки и месячного отчёта определяет точный фильтр.
    final address = AddressSearchQuery(q['search'] ?? '');
    rows.removeWhere(
      (r) =>
          !matches(r, q['filter']) ||
          (!_matches(r, q['search'], const [
            'contact_name',
            'address',
            'account_number',
            'phone',
            'extracted_owner_phone',
            'last_message_text',
          ]) && !address.matches(r['address']?.toString() ?? '')),
    );
    String stamp(_Row row) =>
        "${row['last_message_at'] ?? row['created_at'] ?? ''}";
    rows.sort((a, b) => stamp(b).compareTo(stamp(a)));
    final items = _slice(rows, q);
    return {'summary': summary, 'items': items, 'total': items.length};
  }

  static const _months = [
    'Январь',
    'Февраль',
    'Март',
    'Апрель',
    'Май',
    'Июнь',
    'Июль',
    'Август',
    'Сентябрь',
    'Октябрь',
    'Ноябрь',
    'Декабрь',
  ];
  static const _progress = {
    'greeting_sent',
    'opted_in',
    'wrong_address_reply',
    'tenant_reply',
    'queued',
    'pending',
    'sending',
  };

  static Future<_Row?> _recipients(
    OfflineCacheStore store,
    _Query q, {
    required bool monthly,
  }) async {
    final now = DateTime.now();
    final current = now.toIso8601String().substring(0, 7);
    final month = q[monthly ? 'month' : 'stats_month'] ?? current;
    final date = DateTime.tryParse('$month-01');
    final label = date == null
        ? month
        : '${_months[date.month - 1]} ${date.year}';
    final includeDryRun = monthly && q['include_dry_run'] == 'true';
    final months = <String>{current, month};
    final campaigns = <_Row>[];
    for (final c in await store.getRecords(
      OfflineCollections.whatsappCampaign,
    )) {
      if (!includeDryRun && c['dry_run'] == true) continue;
      if (c['month'] is String) months.add(c['month']);
      if (c['month'] == month) campaigns.add(c);
    }
    campaigns.sort((a, b) => _number(b['id']).compareTo(_number(a['id'])));
    final byAccount = <int, List<_Row>>{};
    final byPhone = <String, List<_Row>>{};
    for (final d in await store.whatsappDeliveriesForMonth(month)) {
      if (!includeDryRun && d['dry_run'] == true) {
        continue;
      }
      if (d['account_id'] != null) {
        (byAccount[_number(d['account_id'])] ??= []).add(d);
      }
      final phone = _phone(d['phone']);
      if (phone.isNotEmpty) (byPhone[phone] ??= []).add(d);
    }
    final results = <_Row>[];
    final notSent = <int>[];
    final summary = <String, int>{'campaigns_count': campaigns.length};
    void increment(String field, [int amount = 1]) =>
        summary[field] = (summary[field] ?? 0) + amount;
    int phones = 0,
        debt = 0,
        debtors = 0,
        opted = 0,
        cold = 0,
        unsubscribed = 0,
        delivered = 0;
    final gisNumbers = <String>{};
    void countGisNumber(Map contact) {
      if (contact['gis_owner_match_direct'] != true ||
          contact['wa_unsubscribed'] == true ||
          contact['wa_opted_in'] == true) {
        return;
      }
      final digits = _phone(contact['canonical_phone'] ?? contact['phone']);
      if (digits.isNotEmpty) gisNumbers.add(digits);
    }

    final directory = await store.getRecords(OfflineCollections.whatsappDirectory);
    final first = directory.firstOrNull;
    final policyKey = 'allow_gis_owner_match_without_consent';
    final policyVersion = first?['gis_policy_version'];
    final policy = first?[policyKey];
    // В снимке уже выбран резервный телефон. Другую настройку можно
    // воспроизвести только по точному сохранённому ответу сервера.
    if (q.containsKey(policyKey) && q[policyKey] != policy?.toString()) {
      return null;
    }
    for (final row in directory) {
      if (row[policyKey] != policy || row['gis_policy_version'] != policyVersion) {
        return null;
      }
      final off = row['is_off_balance'] == true;
      final balance =
          q['off_balance'] ??
          (q.containsKey('location_id') ? 'all' : 'exclude');
      if ((balance == 'exclude' && off) || (balance == 'only' && !off)) {
        continue;
      }
      if ([
        'location_id',
        'boiler_house_id',
      ].any((k) => q[k] != null && '${row[k]}' != q[k])) {
        continue;
      }
      if (!_matches(row, q['search'], const [
        'fio',
        'account_number',
        'address',
        'address_with_apt',
        'location_name',
        'phone',
        'phone_display',
        'extra_phones',
      ])) {
        continue;
      }
      final money = _cents(row['debt_amount']);
      if ((q['only_debtors'] == 'true' && money <= 1) ||
          (q['debt_min'] != null && money < _cents(q['debt_min'])) ||
          (q['debt_max'] != null && money > _cents(q['debt_max'])) ||
          (q['only_missing_dossier'] == 'true' &&
              row['dossier_ready'] == true)) {
        continue;
      }
      final hasPhone = row['has_phone'] == true;
      if (!hasPhone && (monthly || q['only_with_phone'] != 'false')) continue;
      final id = _number(row['account_id']);
      final records = {
        for (final d in [...?byAccount[id], ...?byPhone[_phone(row['phone'])]])
          d['id']: d,
      }.values.toList();
      records.sort((a, b) => '${b['event_at']}'.compareTo('${a['event_at']}'));
      final sent = records.where((r) => r['status'] == 'sent').toList();
      if (q['only_not_sent_this_month'] == 'true' && sent.isNotEmpty) continue;
      final inProgress = records
          .where((r) => _progress.contains(r['status']))
          .length;
      final failed = records.where((r) => r['status'] == 'failed').length;
      final skipped = records
          .where((r) => r['status'] == 'skipped' || r['status'] == 'cancelled')
          .length;
      final status = sent.isNotEmpty
          ? 'sent'
          : inProgress > 0
          ? 'in_progress'
          : records.any((r) => r['status'] == 'unsubscribed') ||
                (records.isEmpty && row['wa_unsubscribed'] == true)
          ? 'unsubscribed'
          : failed > 0
          ? 'failed'
          : skipped > 0
          ? 'skipped'
          : 'not_sent';
      if (hasPhone) {
        phones++;
        if (row['wa_unsubscribed'] == true) {
          unsubscribed++;
        } else if (row['wa_opted_in'] == true) {
          opted++;
        } else if (row['gis_owner_match_direct'] != true) {
          cold++;
        }
        if (!monthly) {
          countGisNumber(row);
          for (final phone in (row['extra_phones'] as List? ?? const []).whereType<Map>()) {
            countGisNumber(phone);
          }
        }
        if (sent.isNotEmpty) delivered++;
      }
      if (money > 1) {
        debt += money;
        debtors++;
      }
      if (monthly) {
        increment('total_with_phone');
        increment('sent_messages_count', sent.length);
        increment(status == 'sent' ? 'sent_accounts_count' : '${status}_count');
        if (status == 'not_sent') notSent.add(id);
        final filter = q['delivery_status'] ?? 'all';
        if (filter != 'all' &&
            (filter == 'skipped_or_failed'
                ? status != 'skipped' && status != 'failed'
                : status != filter)) {
          continue;
        }
      }
      final last = records.firstOrNull;
      final sentAt =
          sent.firstOrNull?['sent_at'] ?? sent.firstOrNull?['event_at'];
      results.add({
        ...row,
        'month_status': status,
        'month_latest_status': last?['status'],
        'sent_this_month_count': sent.length,
        'last_sent_this_month_at': sentAt,
        'last_sent_this_month_campaign': sent.firstOrNull?['campaign_title'],
        if (monthly) ...{
          'sent_count': sent.length,
          'in_progress_count': inProgress,
          'failed_count': failed,
          'skipped_count': skipped,
          'last_sent_at': sentAt,
          'last_event_at': last?['event_at'],
          'last_campaign_title': last?['campaign_title'],
          'last_error': last?['error_message'],
          'deliveries': records,
        },
      });
    }
    results.sort((a, b) {
      final diff = switch (q['sort_by']) {
        'fio' => '${a['fio']}'.compareTo('${b['fio']}'),
        'address' => '${a['address_with_apt']}'.compareTo(
          '${b['address_with_apt']}',
        ),
        'debt_asc' => _cents(a['debt_amount']) - _cents(b['debt_amount']),
        _ => _cents(b['debt_amount']) - _cents(a['debt_amount']),
      };
      return diff == 0
          ? _number(a['account_id']) - _number(b['account_id'])
          : diff;
    });
    return {
      'items': _slice(results, q),
      'total': results.length,
      if (monthly) ...{
        'month': month,
        'month_label': label,
        'summary': summary,
        'campaigns': campaigns,
        'available_months': months.toList()..sort((a, b) => b.compareTo(a)),
        'not_sent_account_ids': notSent,
      } else ...{
        'with_phone_count': phones,
        'debtors_count': debtors,
        'total_debt': debt / 100,
        'opted_in_count': opted,
        'gis_owner_match_count': gisNumbers.length,
        'gis_policy_version': ?policyVersion,
        policyKey: policy ?? gisNumbers.isNotEmpty,
        'cold_count': cold,
        'unsubscribed_count': unsubscribed,
        'stats_month': month,
        'stats_month_label': label,
        'sent_this_month_accounts_count': delivered,
        'not_sent_this_month_accounts_count': phones - delivered,
      },
    };
  }
}
