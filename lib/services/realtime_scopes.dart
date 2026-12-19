import 'dart:async';
import 'dart:collection';

/// Read models which can become stale after a committed domain change.
const equipmentScopes = {
  'boiler_equipment_unit',
  'equipment_boiler',
  'equipment_component',
  'equipment_document',
  'equipment_change_log',
  'incident_equipment_defect',
  'maintenance_task',
};

const networkScopes = {
  'heating_network',
  'network_node',
  'pipe_segment',
  'pipe_inspection',
  'heating_network_photo',
};

const telemetryScopes = {
  'telemetry_config',
  'telemetry_device',
  'telemetry_benchmark',
  'telemetry_commissioning',
  'telemetry_verification',
  'boiler_telemetry_alert',
};

const _financial = {
  '/payment-documents',
  '/billing',
  '/reports',
  '/activity-monitor',
  '/action-logs',
  '/archives',
  '/receipts',
};

Set<String> realtimeHttpPrefixes(String type) {
  if (equipmentScopes.contains(type)) {
    return const {'/equipment', '/boiler-houses', '/incidents', '/maintenance'};
  }
  if (networkScopes.contains(type)) return const {'/heating-network'};
  if (telemetryScopes.contains(type)) {
    return const {'/telemetry', '/boiler-houses', '/incidents'};
  }
  if (type == 'gis_contacts') return const {'/action-logs'};
  if (type.startsWith('gis_')) {
    return {'/gis-details', '/gis', '/action-logs', if (type.startsWith('gis_pd_')) '/payment-documents'};
  }
  return switch (type) {
    'incident' ||
    'incident_comment' ||
    'comment' ||
    'incident_photo' ||
    'incident_attachment' => const {'/incidents', '/action-logs'},
    'boiler_house' || 'boiler_house_photo' => const {'/boiler-houses'},
    'saved_location' || 'saved_location_photo' => const {'/locations', '/payment-documents/locations'},
    'account' || 'account_phone' => const {'/accounts', '/action-logs', '/payment-documents', '/residents'},
    'payment_document' || 'xls_payment_detail' || 'cashier_operation' || 'cashier_shift' => _financial,
    'tariff' => const {'/tariffs', ..._financial},
    'extra_service' ||
    'extra_service_subscriber' ||
    'account_extra_service' => const {'/extra-services', ..._financial},
    'benefit' => const {'/benefits', ..._financial},
    'subsidy' => const {'/subsidies', ..._financial},
    'debt_notice' || 'payment_promise' => const {'/debt-notices', '/activity-monitor', '/action-logs'},
    'legal_case' || 'receipt_reconcile' || 'receipt_reconcile_batch' => const {
      '/legal-cases',
      '/receipt-reconcile',
      '/accounts',
      '/residents',
      '/debt-notices',
      ..._financial,
    },
    'meter' ||
    'meter_reading' ||
    'meter_value' ||
    'meter_settings' ||
    'meter_gis_batch' => const {'/meters', '/meter-readings', '/action-logs', '/gis', '/accounts'},
    'house_document' => const {'/house-documents'},
    'house_work' => const {'/house-works'},
    'work_plan' => const {'/work-plans'},
    'work_report' => const {'/work-reports'},
    'management_company' => const {'/management-companies', '/locations'},
    'chat_read' => const {'/chat/unread-counts'},
    'action_log' => const {'/action-logs'},
    'organization' => const {'/organizations'},
    'org_requisites' => const {'/org-requisites', '/receipts'},
    'user' ||
    'session_event' ||
    'user_permission' ||
    'user_location' => const {'/permissions', '/users', '/activity-monitor'},
    'resident' || 'resident_profile' || 'resident_document' => const {'/resident-dossiers', '/residents'},
    'resident_announcement' => const {'/announcements'},
    'address_matcher_session' || 'address_matcher_rule' => const {'/address-matcher'},
    'backup' => const {'/backups'},
    'whatsapp_campaign' => const {'/whatsapp/campaigns', '/whatsapp/recipients', '/whatsapp/monthly-report'},
    'whatsapp_dialog' => const {'/whatsapp/dialogs'},
    'whatsapp_group' => const {'/whatsapp/groups'},
    'whatsapp_settings' => const {
      '/whatsapp/bot/settings', '/whatsapp/dialogs',
      '/whatsapp/recipients', '/whatsapp/monthly-report',
    },
    'custom_report_preset' => const {'/payment-documents/reports/presets'},
    'operation_job' => const {'/operation-jobs'},
    'whatsapp_proxy' => const {'/whatsapp/proxy', '/whatsapp/session'},
    'pulse_review' => const {'/whatsapp/pulse/reviews'},
    _ => const {},
  };
}

/// A point is usable only where the durable key is the bootstrap primary key.
/// Legal cases and profiles, for example, are stored by account, not row id.
String? realtimePointScope(String collection) => switch (collection) {
  'resident_profile' || 'legal_case' => null,
  'meter_reading' => 'meter_value',
  'account_extra_service' => 'extra_service_subscriber',
  'gis_param' => 'gis_parameter',
  'gis_basis' => 'gis_account_basis',
  'telemetry_event' => 'boiler_telemetry_alert',
  'whatsapp_conversation' => 'whatsapp_dialog',
  'boiler_equipment' => 'boiler_equipment_unit',
  'pulse_reviews' => 'pulse_review',
  _ => collection,
};

Set<int>? realtimePointIds(Set<String>? rawIds, {int limit = 100}) {
  if (rawIds == null || rawIds.isEmpty || rawIds.length > limit) return null;
  final result = rawIds.map(int.tryParse).whereType<int>().where((id) => id > 0).toSet();
  return result.length == rawIds.length ? result : null;
}

/// One shared budget for a committed page. Network reads can overlap, but
/// the writer must await every started task before publishing or retrying.
class RealtimeRefreshPool {
  final void Function() ensureActive;
  final int limit;
  final _waiting = Queue<Completer<void>>();
  int _active = 0;

  RealtimeRefreshPool(this.ensureActive, {this.limit = 4}) : assert(limit > 0);

  Future<void> run(Future<void> Function() task) async {
    if (_active == limit) {
      final ready = Completer<void>();
      _waiting.addLast(ready);
      await ready.future;
    } else {
      _active++;
    }
    try {
      ensureActive();
      await task();
      ensureActive();
    } finally {
      if (_waiting.isEmpty) {
        _active--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  Future<void> each<T>(Iterable<T> values, Future<void> Function(T) task) async {
    final queue = values.iterator;
    var stopped = false;
    Future<void> worker() async {
      try {
        while (!stopped && queue.moveNext()) {
          final item = queue.current;
          await run(() => task(item));
        }
      } catch (_) {
        stopped = true;
        rethrow;
      }
    }

    await Future.wait([for (var n = 0; n < limit; n++) worker()]);
  }
}
