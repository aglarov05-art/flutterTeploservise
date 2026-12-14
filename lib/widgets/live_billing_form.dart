import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/base_api_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/offline_write.dart';
import 'live_conflict_guard.dart';

/// Owns subscriptions only while the dialog is visible. The enclosing list may
/// have a different filter, so a missing row there is not evidence of deletion.
class LiveBillingForm extends ConsumerStatefulWidget {
  const LiveBillingForm({
    super.key,
    required this.entity,
    required this.path,
    required this.record,
    required this.fields,
    required this.selection,
    required this.applySelection,
    required this.builder,
  });

  final String entity;
  final String path;
  final Map<String, dynamic>? record;
  final Map<String, TextEditingController> fields;
  final Map<String, dynamic> Function() selection;
  final void Function(Map<String, dynamic>) applySelection;
  final Widget Function(BuildContext, StateSetter, LiveConflictController)
  builder;

  @override
  ConsumerState<LiveBillingForm> createState() => _LiveBillingFormState();
}

class _LiveBillingFormState extends ConsumerState<LiveBillingForm> {
  late final LiveConflictController _guard;

  @override
  void initState() {
    super.initState();
    final row = widget.record;
    final id = row?['id'];
    _guard = LiveConflictController(
      entityType: widget.entity,
      entityId: id ?? 0,
      initialVersion: row == null ? null : serverVersionOf(row),
      detectChanges: true,
      readCurrentValues: () => {
        ...widget.selection(),
        for (final e in widget.fields.entries)
          e.key: row?[e.key] is num
              ? num.tryParse(e.value.text.replaceAll(',', '.')) ?? e.value.text
              : e.value.text,
      },
      onCleanPatch: (values) {
        for (final entry in widget.fields.entries) {
          if (!values.containsKey(entry.key)) continue;
          final text = values[entry.key]?.toString() ?? '';
          if (entry.value.text != text) entry.value.text = text;
        }
        widget.applySelection(values);
      },
      reloadSnapshot: () async {
        final response = await ref.read(dioProvider).get('/${widget.path}/$id');
        return Map<String, dynamic>.from(response.data as Map);
      },
    );
    if (id != null) {
      _guard.attach(ref.read(realtimeEventBusProvider));
    }
  }

  @override
  void dispose() {
    _guard.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _guard,
    builder: (context, _) => widget.builder(context, setState, _guard),
  );
}
