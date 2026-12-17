const financeEntities = {
  'account',
  'payment_document',
  'cashier_operation',
  'tariff',
  'benefit',
  'subsidy',
  'extra_service',
  'extra_service_subscriber',
  'account_extra_service',
  'gis_pd_penalty',
  'gis_pd_debt',
  'gis_pd_energy',
  'gis_pd_requisite',
  'debt_notice',
  'meter_reading',
  'meter',
  'meter_value',
  'legal_case',
  'receipt_reconcile',
};

/// Финансовое действие может отличаться от типа события синхронизации.
/// Эти же варианты учитывает сервер при фильтрации /action-logs.
const cashActions = {
  'payment',
  'pay_auto',
  'recalc',
  'charge',
  'correction',
  'undo',
  'redo',
};

const legalActions = {
  'stage_changed',
  'case_updated',
  'case_reset',
  'file_uploaded',
  'file_replaced',
  'file_deleted',
  'recovered_manual',
  'unrecovered_manual',
  'recovered_auto_payment',
  'reopened_auto_undo',
  'new_cycle_started',
};

String financeAction(String entity, String action, Map? changes) {
  final operation = changes?['operation'];
  if (entity == 'receipt_reconcile') {
    return switch (operation ?? action) {
      'scan' || 'create' => 'reconcile_scan',
      'apply' => 'reconcile_apply',
      'undo' => 'reconcile_undo',
      _ => action,
    };
  }
  if (entity == 'payment_document' && operation == 'org_period_shift') {
    return 'org_period_shift';
  }
  if (entity == 'payment_document' || entity == 'cashier_operation') {
    final kind = changes?['operation_type'] ?? operation;
    if (entity == 'cashier_operation' &&
        (action == 'create' || action == 'update') &&
        kind is String &&
        cashActions.contains(kind)) {
      return kind;
    }
    if (action == 'pay') return 'payment';
    if (action == 'correct') return 'correction';
  }
  final event = changes?['event_type'];
  if (entity == 'legal_case' &&
      event is String &&
      legalActions.contains(event)) {
    return event;
  }
  return action;
}
