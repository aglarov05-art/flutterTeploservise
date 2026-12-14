import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/incident_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../repositories/sync_repository.dart';
import '../services/comment_service.dart';
import '../services/file_export_helper.dart';
import '../services/incident_print_pdf.dart';
import '../services/permission_service.dart';
import '../services/print_service.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

bool canPrintIncidents(PermissionSnapshot p) =>
    p.hasPermission(PermissionKey.incidentRead) &&
    p.hasPermission(PermissionKey.dataExport);

final incidentPdfSaveProvider = Provider(
  (ref) =>
      (Uint8List bytes, String name) => FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: name,
        mimeType: 'application/pdf',
        subject: name,
      ),
);

/// Freeze the complete journal snapshot and its filtered subset on open.
Future<void> showIncidentPrintSheet(
  BuildContext context,
  WidgetRef ref, {
  required List<IncidentResponse> incidents,
  List<IncidentResponse>? filtered,
  String? scope,
}) async {
  if (incidents.isEmpty ||
      !canPrintIncidents(ref.read(permissionStateProvider))) {
    return;
  }
  final session = TenantService.sessionGeneration;
  final sheet = _IncidentPrintSheet(
    incidents: List.unmodifiable(incidents),
    filtered: filtered == null ? null : List.unmodifiable(filtered),
    scope: scope,
    session: session,
  );
  final message = await showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 540),
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (_) => sheet,
  );
  if (context.mounted &&
      message != null &&
      session == TenantService.sessionGeneration) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}

class _IncidentPrintSheet extends ConsumerStatefulWidget {
  const _IncidentPrintSheet({
    required this.incidents,
    required this.filtered,
    required this.scope,
    required this.session,
  });
  final List<IncidentResponse> incidents;
  final List<IncidentResponse>? filtered;
  final String? scope;
  final int session;

  @override
  ConsumerState<_IncidentPrintSheet> createState() =>
      _IncidentPrintSheetState();
}

class _IncidentPrintSheetState extends ConsumerState<_IncidentPrintSheet> {
  bool get _multiple => widget.filtered != null;
  late bool _table = _multiple;
  late bool _chat = !_multiple;
  bool _filtered = false;
  bool _busy = false;
  String? _error;
  int? _loadedChats;
  List<IncidentResponse> get _records =>
      _filtered ? widget.filtered! : widget.incidents;

  bool _current(bool chat, bool rso) {
    if (!mounted ||
        widget.session != TenantService.sessionGeneration ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final rights = ref.read(permissionStateProvider);
    return canPrintIncidents(rights) &&
        (!chat || rights.hasPermission(PermissionKey.incidentCommentRead)) &&
        (!rso || ref.read(currentOrganizationFunctionProvider).hasRso);
  }

  Future<void> _export({required bool print}) async {
    final rights = ref.read(permissionStateProvider);
    final chat =
        !_table &&
        _chat &&
        rights.hasPermission(PermissionKey.incidentCommentRead);
    final rso = ref.read(currentOrganizationFunctionProvider).hasRso;
    final records = _records;
    if (_busy || records.isEmpty || !_current(chat, rso)) return;
    setState(() {
      _error = null;
      _busy = true;
      _loadedChats = chat ? 0 : null;
    });
    try {
      final comments = <int, List<IncidentComment>>{};
      if (chat) {
        final offline = ref.read(isOfflineProvider);
        // Read history directly. Opening a chat for export could mark it as read.
        for (final incident in records) {
          if (!_current(true, rso)) return;
          final messages = offline || incident.id <= 0
              ? await ref
                    .read(syncRepositoryProvider)
                    .watchComments(incident.id)
                    .first
              : await ref.read(commentServiceProvider).getComments(incident.id);
          if (!_current(true, rso)) return;
          comments[incident.id] = messages;
          setState(() => _loadedChats = comments.length);
        }
        setState(() => _loadedChats = null);
      }
      final names = <int, String>{};
      if (ref
          .read(permissionStateProvider)
          .hasPermission(PermissionKey.userRead)) {
        ref.read(usersMapProvider).value?.forEach((id, user) {
          names[id] = user.formattedDisplayName;
        });
      }
      final bytes = await IncidentPrintPdf.buildPdfBytes(
        incidents: records,
        userNames: names,
        commentsByIncident: comments,
        showRsoDetails: rso,
        journal: _table,
      );
      if (!_current(chat, rso)) return;
      if (names.isNotEmpty &&
          !ref
              .read(permissionStateProvider)
              .hasPermission(PermissionKey.userRead)) {
        setState(
          () =>
              _error = 'Права доступа изменились. Подготовьте документ заново.',
        );
        return;
      }
      final name = _multiple
          ? (_table ? 'Журнал инцидентов' : 'Карточки инцидентов')
          : 'Инцидент №${records.single.id}';
      final file = '$name.pdf';
      if (print) {
        final result = await ref
            .read(printServiceProvider)
            .printPdf(bytes: bytes, jobName: name, fallbackFileName: file);
        if (!mounted || !_current(chat, rso) || result.isCancelled) return;
        if (result.isFailed) {
          setState(
            () => _error =
                'Не удалось напечатать документ. Сохраните PDF и откройте его для печати.',
          );
        } else {
          Navigator.pop(context, result.message);
        }
      } else {
        final saved = await ref.read(incidentPdfSaveProvider)(bytes, file);
        if (mounted &&
            _current(chat, rso) &&
            saved != null &&
            saved.isNotEmpty) {
          Navigator.pop(context, 'PDF сохранён');
        }
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = _loadedChats != null
              ? 'Не удалось загрузить переписку. Повторите попытку или отключите её печать.'
              : 'Не удалось подготовить документ. Повторите попытку.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rights = ref.watch(permissionStateProvider);
    final allowed =
        canPrintIncidents(rights) &&
        widget.session == TenantService.sessionGeneration;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IosSheetHeader(
              title: _multiple ? 'Печать журнала' : 'Печать инцидента',
              subtitle: allowed
                  ? (_multiple
                        ? widget.scope
                        : '№${widget.incidents.single.id}')
                  : null,
              icon: Icons.print_rounded,
              onClose: () => Navigator.pop(context),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              child: !allowed
                  ? const Text(
                      'Права доступа изменились. Откройте журнал заново.',
                    )
                  : _options(rights, ref.watch(isOfflineProvider)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _options(PermissionSnapshot rights, bool offline) {
    final theme = Theme.of(context);
    final count = _records.length;
    final filtered = widget.filtered;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (filtered != null && filtered.length != widget.incidents.length) ...[
          IosSegmentedControl<bool>(
            segments: {
              false: 'Все · ${widget.incidents.length}',
              true: 'По фильтру · ${filtered.length}',
            },
            selected: _filtered,
            onChanged: (v) {
              if (_busy) return;
              setState(() {
                _filtered = v;
                _error = null;
              });
            },
          ),
          const SizedBox(height: 12),
        ],
        if (_multiple) ...[
          IosSegmentedControl<bool>(
            segments: const {true: 'Таблица', false: 'Карточки'},
            selected: _table,
            onChanged: (v) {
              if (_busy) return;
              setState(() {
                _table = v;
                _error = null;
              });
            },
          ),
          const SizedBox(height: 12),
        ],
        IosGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _multiple
                    ? 'Инцидентов в документе · $count'
                    : widget.incidents.single.title ?? 'Инцидент',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 5),
              Text(
                _table
                    ? 'Компактный журнал А4. Длинные названия и адреса сокращаются.'
                    : 'Подробная карточка А4 с описанием, адресами и сохранённым ответом. '
                          '${_multiple ? "Каждый инцидент с новой страницы." : "Несохранённые правки в PDF не попадут."}',
                style: theme.textTheme.bodySmall,
              ),
              if (!_table &&
                  rights.hasPermission(PermissionKey.incidentCommentRead))
                SwitchListTile.adaptive(
                  key: const Key('incident_print_chat'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Переписка'),
                  value: _chat,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                          _chat = v;
                          _error = null;
                        }),
                ),
              if (offline)
                Text(
                  'Без сети доступны только сохранённые на устройстве данные.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppTheme.orange(context),
                  ),
                ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              _error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: 16),
        if (_busy) ...[
          LinearProgressIndicator(
            value: _loadedChats == null ? null : _loadedChats! / count,
          ),
          const SizedBox(height: 8),
          Text(
            _loadedChats != null
                ? 'Загрузка переписки · $_loadedChats из $count'
                : 'Подготовка документа…',
            textAlign: TextAlign.center,
          ),
        ] else
          _buttons(count > 0),
      ],
    );
  }

  Widget _buttons(bool enabled) {
    final save = OutlinedButton.icon(
      key: const Key('incident_pdf_save'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
      ),
      icon: const Icon(Icons.file_download_outlined),
      label: const Text('Сохранить PDF'),
      onPressed: enabled ? () => _export(print: false) : null,
    );
    final print = FilledButton.icon(
      key: const Key('incident_pdf_print'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
      ),
      icon: const Icon(Icons.print_outlined),
      label: const Text('Печать'),
      onPressed: enabled ? () => _export(print: true) : null,
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < MediaQuery.textScalerOf(context).scale(350)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [print, const SizedBox(height: 8), save],
          );
        }
        return Row(
          children: [
            Expanded(flex: 3, child: save),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: print),
          ],
        );
      },
    );
  }
}
