import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/legal_case_models.dart';
import '../models/permission_key.dart';
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/legal_case_badge.dart';
import '../widgets/legal_case_sheet.dart';
import '../widgets/month_year_picker_dialog.dart';

/// Экран уведомлений о задолженности — переработанный.
/// Разные шаблоны карточек по типам, массовые операции, PDF, WhatsApp.
class DebtNoticesScreen extends ConsumerStatefulWidget {
  const DebtNoticesScreen({super.key});

  @override
  ConsumerState<DebtNoticesScreen> createState() => _DebtNoticesScreenState();
}

class _DebtNoticesScreenState extends ConsumerState<DebtNoticesScreen>
    with RealtimeScreenMixin<DebtNoticesScreen> {
  List<Map<String, dynamic>> _notices = [];
  bool _isLoading = true;
  String? _error;
  String? _filterType;
  String? _filterStatus;

  // ── Кэш аккаунтов (загружается 1 раз) ──
  List<Map<String, dynamic>>? _cachedAccounts;
  bool _isPickerOpen = false;

  // ── Режим множественного выбора ──
  bool _selectionMode = false;
  final Set<int> _selectedIds = {};

  static const Map<String, String> typeLabels = {
    'warning': 'Предупреждение',
    'pretrial': 'Досудебная',
    'court': 'Судебное',
  };
  static const Map<String, IconData> typeIcons = {
    'warning': Icons.warning_amber,
    'pretrial': Icons.gavel,
    'court': Icons.balance,
  };
  static const Map<String, String> statusLabels = {
    'draft': 'Черновик',
    'sent': 'Отправлено',
    'delivered': 'Доставлено',
    'returned': 'Возвращено',
  };

  Color _typeColor(BuildContext context, String? type) {
    return switch (type) {
      'warning' => AppTheme.orange(context),
      'pretrial' => AppTheme.red(context),
      'court' => AppTheme.systemPurple,
      _ => Colors.grey,
    };
  }

  Color _statusColor(BuildContext context, String? status) {
    return switch (status) {
      'draft' => Colors.grey,
      'sent' => AppTheme.accent(context),
      'delivered' => AppTheme.green(context),
      'returned' => AppTheme.red(context),
      _ => Colors.grey,
    };
  }

  // Метки услуг для разбивки
  static const Map<String, String> _serviceLabels = {
    'heating': 'Отопление',
    'hot_water': 'Горячая вода',
    'maintenance': 'Техобслуживание',
    'waste': 'ТБО',
    'odn_electricity': 'ОДН электр.',
    'odn_water': 'ОДН вода',
  };

  @override
  void initState() {
    super.initState();
    _load();
    _preloadAccounts();
    subscribeRealtime(
      const {
        'debt_notice',
        'payment_document',
        'cashier_operation',
        'account',
        'legal_case',
      },
      window: const Duration(milliseconds: 150),
      onEvents: (events) {
        if (events.any((e) => e.entityType == 'account')) {
          _preloadAccounts();
        }
        final onlyPatchable = events.isNotEmpty &&
            events.every(
              (e) =>
                  (e.entityType == 'debt_notice' || e.entityType == 'legal_case') &&
                  !e.isBulkReload,
            );
        if (onlyPatchable) {
          var current = List<Map<String, dynamic>>.from(_notices);
          var ok = true;
          for (final ev in events) {
            if (ev.entityType == 'legal_case') {
              final ed = ev.entityData;
              if (ed == null) {
                ok = false;
                break;
              }
              final accId = _extractLegalAccountId(ev, ed);
              if (accId == null) {
                ok = false;
                break;
              }
              final summary = LegalCaseSummary.fromJson(ed);
              final normalized = summary.toJson();
              final isActive = summary.isActiveCourtDecision;
              current = [
                for (final n in current)
                  if ((n['account_id'] as num?)?.toInt() == accId)
                    {
                      ...n,
                      'legal_case': normalized,
                      'has_court_decision': isActive,
                    }
                  else
                    n,
              ];
            } else {
              final patched = RealtimeListPatcher.applyMaps(
                current,
                ev,
                matchesFilter: (m) {
                  if (_filterType != null && m['notice_type'] != _filterType) {
                    return false;
                  }
                  if (_filterStatus != null && m['status'] != _filterStatus) {
                    return false;
                  }
                  return true;
                },
              );
              if (patched == null) {
                ok = false;
                break;
              }
              current = patched;
            }
          }
          if (ok) {
            setState(() {
              _notices = current;
              RealtimeListPatcher.pruneSelection<int, Map<String, dynamic>>(
                _selectedIds,
                _notices,
                (n) => n['id'] as int?,
              );
              if (_selectedIds.isEmpty) _selectionMode = false;
            });
            return;
          }
        }
        _load(silent: true);
      },
    );
  }

  int? _extractLegalAccountId(
    RealtimeDomainEvent ev,
    Map<String, dynamic> ed,
  ) {
    final fromData = ed['account_id'];
    if (fromData is num) return fromData.toInt();
    if (fromData is String) {
      final parsed = int.tryParse(fromData);
      if (parsed != null) return parsed;
    }
    if (ev.parentType == 'account' && ev.parentId != null) {
      return ev.parentId;
    }
    final rawId = ev.entityId;
    return rawId == null ? null : int.tryParse(rawId);
  }

  void _applyLegalCasePatchToNotices(
    int accountId,
    Map<String, dynamic> summaryJson,
  ) {
    if (!mounted) return;
    final summary = LegalCaseSummary.fromJson(summaryJson);
    final normalized = summary.toJson();
    final isActive = summary.isActiveCourtDecision;
    setState(() {
      _notices = [
        for (final n in _notices)
          if ((n['account_id'] as num?)?.toInt() == accountId)
            {
              ...n,
              'legal_case': normalized,
              'has_court_decision': isActive,
            }
          else
            n,
      ];
    });
  }

  Future<void> _openLegalCaseForNotice(Map<String, dynamic> n) async {
    final accId = (n['account_id'] as num?)?.toInt();
    if (accId == null) return;
    final updated = await showLegalCaseSheet(
      context,
      accountId: accId,
      accountNumber: n['account_number']?.toString(),
      fio: n['fio']?.toString(),
      address: n['address']?.toString(),
      initialSummary: LegalCaseSummary.tryFromDynamic(n['legal_case']),
    );
    if (!mounted || updated == null) return;
    _applyLegalCasePatchToNotices(accId, updated.summary.toJson());
  }

  /// Предзагрузка аккаунтов в фоне — чтобы пикер открывался мгновенно
  Future<void> _preloadAccounts() async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/accounts/', queryParameters: {'limit': 10000});
      if (resp.statusCode == 200 && mounted) {
        _cachedAccounts = (resp.data as List).cast<Map<String, dynamic>>();
      }
    } catch (_) {}
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() { _isLoading = true; _error = null; });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{'limit': 500};
      if (_filterType != null) params['notice_type'] = _filterType;
      if (_filterStatus != null) params['status'] = _filterStatus;
      final resp = await dio.get('/debt-notices/', queryParameters: params);
      if (!mounted) return;
      if (resp.statusCode == 200) {
        setState(() {
          _notices = (resp.data as List).cast<Map<String, dynamic>>();
          RealtimeListPatcher.pruneSelection<int, Map<String, dynamic>>(
            _selectedIds,
            _notices,
            (n) => n['id'] as int?,
          );
          if (_selectedIds.isEmpty) _selectionMode = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      if (!silent || _notices.isEmpty) setState(() => _error = '$e');
    }
    if (mounted) setState(() => _isLoading = false);
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggleSelection(int id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _selectionMode = false;
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _selectAll() {
    setState(() {
      if (_selectedIds.length == _notices.length) {
        _selectedIds.clear();
        _selectionMode = false;
      } else {
        _selectedIds.addAll(_notices.map((n) => n['id'] as int));
      }
    });
  }

  List<Map<String, dynamic>> get _selectedNotices =>
      _notices.where((n) => _selectedIds.contains(n['id'])).toList();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: _selectionMode ? _buildSelectionAppBar(theme) : _buildNormalAppBar(theme),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              // Фильтры
              SizedBox(
                height: 52,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  children: [
                    _typeChip(null, 'Все', Icons.grid_view_rounded),
                    ...typeLabels.entries.map((e) => _typeChip(e.key, e.value, typeIcons[e.key]!)),
                    const SizedBox(width: 12),
                    ...statusLabels.entries.map((e) => _statusChip(e.key, e.value)),
                  ],
                ),
              ),
              if (_selectionMode && _selectedIds.isNotEmpty) _buildSelectionSummary(theme),
              Expanded(child: _buildBody(theme)),
            ],
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildNormalAppBar(ThemeData theme) {
    return AppBar(
      title: const Text('Уведомления о задолженности'),
      actions: [
        IosCircleIconButton(
          icon: Icons.flash_on_rounded,
          tooltip: 'Массовое формирование',
          onPressed: _massCreate,
        ),
        const SizedBox(width: 6),
        IosCircleIconButton(
          icon: Icons.add_rounded,
          tooltip: 'Создать',
          onPressed: () => _edit(null),
        ),
        const SizedBox(width: 12),
      ],
    );
  }

  PreferredSizeWidget _buildSelectionAppBar(ThemeData theme) {
    return AppBar(
      leading: Center(
        child: IosCircleIconButton(
          icon: Icons.close_rounded,
          tooltip: 'Отмена',
          onPressed: _exitSelectionMode,
        ),
      ),
      title: Text('${_selectedIds.length} выбрано'),
      actions: [
        IosCircleIconButton(
          icon: _selectedIds.length == _notices.length
              ? Icons.deselect_rounded
              : Icons.select_all_rounded,
          tooltip: _selectedIds.length == _notices.length
              ? 'Снять все'
              : 'Выбрать все',
          onPressed: _selectAll,
        ),
        const SizedBox(width: 6),
        IosCircleIconButton(
          icon: Icons.picture_as_pdf_rounded,
          iconColor: AppTheme.red(context),
          tooltip: 'Экспорт PDF',
          onPressed: _selectedIds.isEmpty ? null : () => _exportSelectedPdf(),
        ),
        const SizedBox(width: 6),
        IosCirclePopupMenuButton<String>(
          icon: Icons.more_horiz_rounded,
          tooltip: 'Ещё',
          onSelected: (v) {
            if (v == 'whatsapp') _shareSelectedWhatsApp();
            if (v == 'share') _shareSelectedPdf();
            if (v == 'delete') _massDelete();
          },
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'whatsapp',
              child: ListTile(
                leading: Icon(Icons.chat_rounded,
                    color: AppTheme.green(context), size: 20),
                title: const Text('Отправить в WhatsApp'),
              ),
            ),
            PopupMenuItem(
              value: 'share',
              child: ListTile(
                leading: Icon(Icons.share_rounded,
                    color: AppTheme.accent(context), size: 20),
                title: const Text('Поделиться'),
              ),
            ),
            PopupMenuItem(
              value: 'delete',
              child: ListTile(
                leading: Icon(Icons.delete_sweep_rounded,
                    color: AppTheme.red(context), size: 20),
                title: const Text('Удалить выбранные'),
              ),
            ),
          ],
        ),
        const SizedBox(width: 12),
      ],
    );
  }

  Widget _buildSelectionSummary(ThemeData theme) {
    final selected = _selectedNotices;
    final totalDebt = selected.fold<double>(0, (s, n) => s + ((n['debt_amount'] as num?)?.toDouble() ?? 0));
    final types = <String, int>{};
    for (final n in selected) {
      final t = n['notice_type'] as String? ?? 'warning';
      types[t] = (types[t] ?? 0) + 1;
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: AppTheme.subtleFill(context),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: AppTheme.accent(context)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Общий долг: ${totalDebt.toStringAsFixed(2)} ₽  •  ${types.entries.map((e) => '${typeLabels[e.key] ?? e.key}: ${e.value}').join(', ')}',
              style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _typeChip(String? type, String label, IconData icon) {
    final selected = _filterType == type;
    final color = type != null ? _typeColor(context, type) : AppTheme.accent(context);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: FilterChip(
        selected: selected,
        label: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: selected ? Colors.white : color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11, color: selected ? Colors.white : null)),
        ]),
        selectedColor: color,
        onSelected: (_) { setState(() => _filterType = selected ? null : type); _load(); },
      ),
    );
  }

  Widget _statusChip(String status, String label) {
    final selected = _filterStatus == status;
    final color = _statusColor(context, status);
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: FilterChip(
        selected: selected,
        label: Text(label, style: TextStyle(fontSize: 10, color: selected ? Colors.white : color)),
        selectedColor: color,
        onSelected: (_) { setState(() => _filterStatus = selected ? null : status); _load(); },
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return IosEmptyState(
        icon: Icons.error_outline_rounded,
        iconColor: AppTheme.red(context),
        title: 'Ошибка загрузки',
        subtitle: _error!,
        action: FilledButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );
    }
    if (_notices.isEmpty) {
      return IosEmptyState(
        icon: Icons.mark_email_read_rounded,
        iconColor: AppTheme.accent(context),
        title: 'Нет уведомлений',
        subtitle: 'Сформируйте уведомления должникам массово или создайте вручную',
        action: FilledButton.icon(
          onPressed: _massCreate,
          icon: const Icon(Icons.flash_on_rounded, size: 18),
          label: const Text('Массовое формирование'),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        itemCount: _notices.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _buildNoticeCard(_notices[i], theme),
      ),
    );
  }

  Widget _buildNoticeCard(Map<String, dynamic> n, ThemeData theme) {
    final type = n['notice_type'] as String? ?? 'warning';
    final isSelected = _selectedIds.contains(n['id']);

    return GestureDetector(
      onLongPress: () {
        if (!_selectionMode) {
          setState(() {
            _selectionMode = true;
            _selectedIds.add(n['id'] as int);
          });
        }
      },
      child: IosGlassCard(
        tintColor: isSelected ? AppTheme.accent(context) : null,
        onTap: () {
          if (_selectionMode) {
            _toggleSelection(n['id'] as int);
          } else {
            _showDetailSheet(n);
          }
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildCardHeader(n, theme, isSelected),
            if (type == 'warning') _buildWarningContent(n, theme),
            if (type == 'pretrial') _buildPretrialContent(n, theme),
            if (type == 'court') _buildCourtContent(n, theme),
          ],
        ),
      ),
    );
  }

  Widget _buildCardHeader(Map<String, dynamic> n, ThemeData theme, bool isSelected) {
    final cs = theme.colorScheme;
    final red = AppTheme.red(context);
    final accent = AppTheme.accent(context);
    final type = n['notice_type'] as String? ?? 'warning';
    final status = n['status'] as String? ?? 'draft';
    final color = _typeColor(context, type);
    final stColor = _statusColor(context, status);
    final icon = typeIcons[type] ?? Icons.mail_rounded;
    final debt = (n['debt_amount'] as num?)?.toDouble() ?? 0;
    final accId = (n['account_id'] as num?)?.toInt();
    final legalCase = LegalCaseSummary.tryFromDynamic(n['legal_case']);
    final hasCourtDecision = n['has_court_decision'] == true;
    final hasVisibleLegalBadge =
        (legalCase?.isActiveCourtDecision ?? false) ||
        (legalCase == null && hasCourtDecision) ||
        (legalCase != null && (legalCase.isInWork || legalCase.isRecovered));
    final canReadLegal = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.legalCaseRead);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 0),
      child: Row(
        children: [
          if (_selectionMode)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Icon(
                isSelected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                color: isSelected ? accent : cs.onSurface.withAlpha(110),
                size: 22,
              ),
            ),
          IosSquircleIcon(icon: icon, color: color, size: 36),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  n['fio'] ?? 'Без ФИО',
                  style: TextStyle(
                    fontWeight: FontWeight.w600, fontSize: 14.5,
                    color: cs.onSurface,
                  ),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  'ЛС: ${n['account_number'] ?? ''} · ${n['address'] ?? ''}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(140)),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                ),
                if (hasVisibleLegalBadge) ...[
                  const SizedBox(height: 5),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: LegalCaseStatusBadge(
                      legalCase: legalCase,
                      hasCourtDecisionFallback: hasCourtDecision,
                      compact: true,
                      showRecovered: true,
                      onTap: canReadLegal && accId != null
                          ? () => _openLegalCaseForNotice(n)
                          : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${debt.toStringAsFixed(2)} ₽',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: red),
              ),
              const SizedBox(height: 3),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosStatusPill(label: n['notice_type_label'] ?? type, color: color),
                  const SizedBox(width: 4),
                  IosStatusPill(label: n['status_label'] ?? status, color: stColor),
                ],
              ),
            ],
          ),
          if (!_selectionMode)
            PopupMenuButton<String>(
              padding: EdgeInsets.zero,
              iconSize: 20,
              icon: Icon(Icons.more_horiz_rounded, color: cs.onSurface.withAlpha(150)),
              onSelected: (v) {
                if (v == 'legal_case') _openLegalCaseForNotice(n);
                if (v == 'edit') _edit(n);
                if (v == 'send') _updateStatus(n['id'] as int, 'sent');
                if (v == 'deliver') _updateStatus(n['id'] as int, 'delivered');
                if (v == 'pdf') _exportSinglePdf(n);
                if (v == 'whatsapp') _shareSingleWhatsApp(n);
                if (v == 'delete') _delete(n['id'] as int);
              },
              itemBuilder: (_) => [
                if (canReadLegal && accId != null)
                  PopupMenuItem(
                    value: 'legal_case',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.gavel_rounded,
                        size: 18,
                        color: (legalCase?.isActiveCourtDecision ?? hasCourtDecision)
                            ? red
                            : AppTheme.systemPurple,
                      ),
                      title: const Text(
                        'Этапы взыскания / Суд',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ),
                const PopupMenuItem(value: 'edit', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.edit_rounded, size: 18), title: Text('Редактировать', style: TextStyle(fontSize: 13)))),
                if (status == 'draft')
                  PopupMenuItem(value: 'send', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.send_rounded, size: 18, color: accent), title: const Text('Отметить отправленным', style: TextStyle(fontSize: 13)))),
                if (status == 'sent')
                  PopupMenuItem(value: 'deliver', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.mark_email_read_rounded, size: 18, color: AppTheme.green(context)), title: const Text('Отметить доставленным', style: TextStyle(fontSize: 13)))),
                PopupMenuItem(value: 'pdf', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.picture_as_pdf_rounded, size: 18, color: red), title: const Text('Экспорт PDF', style: TextStyle(fontSize: 13)))),
                PopupMenuItem(value: 'whatsapp', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.chat_rounded, size: 18, color: AppTheme.green(context)), title: const Text('WhatsApp', style: TextStyle(fontSize: 13)))),
                PopupMenuItem(value: 'delete', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.delete_outline_rounded, size: 18, color: red), title: const Text('Удалить', style: TextStyle(fontSize: 13)))),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildWarningContent(Map<String, dynamic> n, ThemeData theme) {
    final orange = AppTheme.orange(context);
    final isDark = theme.brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: orange.withAlpha(isDark ? 30 : 18),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: orange.withAlpha(isDark ? 70 : 45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Просим погасить задолженность',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: orange),
            ),
            const SizedBox(height: 3),
            Text(
              'Период: ${_periodText(n)} · Дата: ${n['issued_date'] ?? ''}',
              style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurface.withAlpha(155)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPretrialContent(Map<String, dynamic> n, ThemeData theme) {
    final red = AppTheme.red(context);
    final isDark = theme.brightness == Brightness.dark;
    final breakdown = n['debt_breakdown'] as Map<String, dynamic>? ?? {};
    final services = breakdown.entries.where((e) => (e.value as num?)?.toDouble() != null && (e.value as num).toDouble() > 0).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: red.withAlpha(isDark ? 28 : 16),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: red.withAlpha(isDark ? 70 : 45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.gavel_rounded, size: 14, color: red),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'Досудебная претензия — разбивка по услугам',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: red),
                  ),
                ),
              ],
            ),
            if (services.isNotEmpty) ...[
              const SizedBox(height: 6),
              ...services.map((e) => Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    const SizedBox(width: 18),
                    Expanded(
                      child: Text(
                        _serviceLabels[e.key] ?? e.key,
                        style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurface.withAlpha(170)),
                      ),
                    ),
                    Text(
                      '${(e.value as num).toDouble().toStringAsFixed(2)} ₽',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: red),
                    ),
                  ],
                ),
              )),
            ],
            const SizedBox(height: 4),
            Text(
              'Период: ${_periodText(n)} · Срок оплаты: 15 дней',
              style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurface.withAlpha(145)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCourtContent(Map<String, dynamic> n, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final breakdown = n['debt_breakdown'] as Map<String, dynamic>? ?? {};
    final totalFromBreakdown = breakdown.values
        .whereType<num>()
        .fold<double>(0, (s, v) => s + v.toDouble());

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppTheme.systemPurple.withAlpha(isDark ? 30 : 16),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.systemPurple.withAlpha(isDark ? 75 : 50)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.balance_rounded, size: 14, color: AppTheme.systemPurple),
                SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'Подготовка искового заявления',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppTheme.systemPurple),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            _legalRef('Ст. 153, 155 ЖК РФ', 'обязанность оплаты', theme),
            _legalRef('П. 14 ст. 155 ЖК РФ', 'начисление пени', theme),
            _legalRef('Ст. 122 ГПК РФ', 'судебный приказ', theme),
            const SizedBox(height: 6),
            if (totalFromBreakdown > 0)
              Text(
                'Сумма долга по услугам: ${totalFromBreakdown.toStringAsFixed(2)} ₽ + возможны пени и госпошлина',
                style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: AppTheme.systemPurple),
              ),
            const SizedBox(height: 2),
            Text(
              'Период: ${_periodText(n)} · Дата: ${n['issued_date'] ?? ''}',
              style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurface.withAlpha(145)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _legalRef(String article, String desc, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(left: 18, bottom: 2),
      child: Row(
        children: [
          const Text('• ', style: TextStyle(fontSize: 10.5, color: AppTheme.systemPurple)),
          Text(article, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: AppTheme.systemPurple)),
          Text(' — $desc', style: TextStyle(fontSize: 10.5, color: theme.colorScheme.onSurface.withAlpha(165))),
        ],
      ),
    );
  }

  String _periodText(Map<String, dynamic> n) {
    final from = n['period_from'] as String?;
    final to = n['period_to'] as String?;
    if (from != null && to != null) return '$from — $to';
    if (to != null) return to;
    if (from != null) return from;
    return '—';
  }

  // ═══════════════════════════════════════════════════════════════════
  //  ДЕТАЛЬНЫЙ ПРОСМОТР (bottom sheet)
  // ═══════════════════════════════════════════════════════════════════

  void _showDetailSheet(Map<String, dynamic> n) {
    final theme = Theme.of(context);
    final red = AppTheme.red(context);
    final type = n['notice_type'] as String? ?? 'warning';
    final status = n['status'] as String? ?? 'draft';
    final color = _typeColor(context, type);
    final debt = (n['debt_amount'] as num?)?.toDouble() ?? 0;
    final breakdown = n['debt_breakdown'] as Map<String, dynamic>? ?? {};
    final textContent = n['text_content'] as String?;
    final accId = (n['account_id'] as num?)?.toInt();
    final legalCase = LegalCaseSummary.tryFromDynamic(n['legal_case']);
    final hasCourtDecision = n['has_court_decision'] == true;
    final canReadLegal = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.legalCaseRead);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        minChildSize: 0.45,
        expand: false,
        builder: (_, scrollCtrl) => Container(
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
          ),
          child: Column(
            children: [
              IosSheetHeader(
                title: typeLabels[type] ?? type,
                subtitle: n['fio'] ?? '',
                icon: typeIcons[type] ?? Icons.mail_rounded,
                iconColor: color,
              ),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    IosGlassCard(
                      tintColor: red,
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Сумма задолженности',
                              style: TextStyle(fontSize: 13.5, color: theme.colorScheme.onSurface.withAlpha(160)),
                            ),
                          ),
                          Text(
                            '${debt.toStringAsFixed(2)} ₽',
                            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: red),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (canReadLegal && accId != null) ...[
                      IosGlassCard(
                        tintColor: (legalCase?.isActiveCourtDecision ??
                                hasCourtDecision)
                            ? red
                            : AppTheme.systemPurple,
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                IosSquircleIcon(
                                  icon: Icons.gavel_rounded,
                                  color: (legalCase?.isActiveCourtDecision ??
                                          hasCourtDecision)
                                      ? red
                                      : AppTheme.systemPurple,
                                  size: 32,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Судебная воронка ЛС',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: theme.colorScheme.onSurface
                                              .withAlpha(150),
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      if (legalCase != null &&
                                          (legalCase.isActiveCourtDecision ||
                                              legalCase.isInWork ||
                                              legalCase.isRecovered))
                                        LegalCaseStatusBadge(
                                          legalCase: legalCase,
                                          hasCourtDecisionFallback:
                                              hasCourtDecision,
                                          showRecovered: true,
                                        )
                                      else
                                        const Text(
                                          'Не в работе',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton.tonalIcon(
                                key: const Key('debt_notice_open_legal_case_btn'),
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  _openLegalCaseForNotice(n);
                                },
                                icon: const Icon(Icons.gavel_rounded, size: 17),
                                label: const Text('Этапы взыскания / Решение суда'),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    IosGlassCard(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          _detailRow('Лицевой счёт', n['account_number'] ?? '—', theme),
                          _detailRow('Адрес', n['address'] ?? '—', theme),
                          _detailRow('Телефон', n['phone'] ?? '—', theme),
                          _detailRow('Период', _periodText(n), theme),
                          _detailRow('Дата формирования', n['issued_date'] ?? '—', theme),
                          if (n['sent_date'] != null) _detailRow('Дата отправки', n['sent_date'], theme),
                          _detailRow('Статус', statusLabels[status] ?? status, theme),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (breakdown.isNotEmpty) ...[
                      const IosSectionHeader('Разбивка по услугам'),
                      IosGlassCard(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          children: breakdown.entries
                              .where((e) => (e.value as num?)?.toDouble() != null && (e.value as num).toDouble() > 0)
                              .map((e) => Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: Row(
                                      children: [
                                        Container(width: 4, height: 16, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
                                        const SizedBox(width: 8),
                                        Expanded(child: Text(_serviceLabels[e.key] ?? e.key, style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurface))),
                                        Text('${(e.value as num).toDouble().toStringAsFixed(2)} ₽', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: red)),
                                      ],
                                    ),
                                  ))
                              .toList(),
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (textContent != null && textContent.isNotEmpty) ...[
                      const IosSectionHeader('Текст уведомления'),
                      IosGlassCard(
                        padding: const EdgeInsets.all(14),
                        child: Text(textContent, style: TextStyle(fontSize: 12.5, height: 1.5, color: theme.colorScheme.onSurface)),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (n['note'] != null && (n['note'] as String).isNotEmpty) ...[
                      const IosSectionHeader('Примечание'),
                      IosGlassCard(
                        padding: const EdgeInsets.all(14),
                        child: Text(n['note'], style: TextStyle(fontSize: 12.5, color: theme.colorScheme.onSurface.withAlpha(175))),
                      ),
                      const SizedBox(height: 14),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () { Navigator.pop(ctx); _exportSinglePdf(n); },
                            icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                            label: const Text('PDF'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () { Navigator.pop(ctx); _shareSingleWhatsApp(n); },
                            icon: Icon(Icons.chat_rounded, size: 18, color: AppTheme.green(ctx)),
                            label: const Text('WhatsApp'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () { Navigator.pop(ctx); _edit(n); },
                            icon: const Icon(Icons.edit_rounded, size: 18),
                            label: const Text('Изм.'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant)),
          ),
          Expanded(child: Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: theme.colorScheme.onSurface))),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  //  PDF ГЕНЕРАЦИЯ
  // ═══════════════════════════════════════════════════════════════════

  Future<({Uint8List bytes, String fileName})> _generatePdfBytesForNotices(
      List<Map<String, dynamic>> notices) async {
    // Загружаем кириллический шрифт
    final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
    final ttf = pw.Font.ttf(fontData);

    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
    );

    for (final n in notices) {
      final type = n['notice_type'] as String? ?? 'warning';
      final debt = (n['debt_amount'] as num?)?.toDouble() ?? 0;
      final breakdown = n['debt_breakdown'] as Map<String, dynamic>? ?? {};
      final textContent = n['text_content'] as String?;

      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(40),
          theme: pw.ThemeData.withFont(base: ttf, bold: ttf),
          build: (pw.Context context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // Заголовок
                pw.Center(
                  child: pw.Text(
                    type == 'warning' ? 'УВЕДОМЛЕНИЕ О ЗАДОЛЖЕННОСТИ'
                      : type == 'pretrial' ? 'ДОСУДЕБНАЯ ПРЕТЕНЗИЯ'
                      : 'СУДЕБНОЕ УВЕДОМЛЕНИЕ',
                    style: pw.TextStyle(font: ttf, fontSize: 18, fontWeight: pw.FontWeight.bold),
                  ),
                ),
                pw.SizedBox(height: 6),
                pw.Center(
                  child: pw.Text(
                    'от ${n['issued_date'] ?? '—'}',
                    style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700),
                  ),
                ),
                pw.SizedBox(height: 20),
                pw.Divider(thickness: 1.5),
                pw.SizedBox(height: 14),

                // Данные
                _pdfInfoRow('Кому:', n['fio'] ?? '—', ttf),
                _pdfInfoRow('Лицевой счёт:', n['account_number'] ?? '—', ttf),
                _pdfInfoRow('Адрес:', n['address'] ?? '—', ttf),
                _pdfInfoRow('Период:', _periodText(n), ttf),
                pw.SizedBox(height: 14),

                // Сумма
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('ОБЩАЯ ЗАДОЛЖЕННОСТЬ:', style: pw.TextStyle(font: ttf, fontSize: 14, fontWeight: pw.FontWeight.bold)),
                    pw.Text('${debt.toStringAsFixed(2)} руб.', style: pw.TextStyle(font: ttf, fontSize: 14, fontWeight: pw.FontWeight.bold)),
                  ],
                ),
                pw.SizedBox(height: 12),

                // Разбивка для pretrial и court
                if ((type == 'pretrial' || type == 'court') && breakdown.isNotEmpty) ...[
                  pw.Text('Разбивка по услугам:', style: pw.TextStyle(font: ttf, fontSize: 11, fontWeight: pw.FontWeight.bold)),
                  pw.SizedBox(height: 6),
                  pw.Table(
                    border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
                    columnWidths: {
                      0: const pw.FlexColumnWidth(3),
                      1: const pw.FlexColumnWidth(1),
                    },
                    children: [
                      pw.TableRow(
                        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                        children: [
                          pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text('Услуга', style: pw.TextStyle(font: ttf, fontWeight: pw.FontWeight.bold, fontSize: 10))),
                          pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text('Долг', style: pw.TextStyle(font: ttf, fontWeight: pw.FontWeight.bold, fontSize: 10), textAlign: pw.TextAlign.right)),
                        ],
                      ),
                      ...breakdown.entries.where((e) => (e.value as num?)?.toDouble() != null && (e.value as num).toDouble() > 0).map((e) => pw.TableRow(
                        children: [
                          pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text(_serviceLabels[e.key] ?? e.key, style: pw.TextStyle(font: ttf, fontSize: 10))),
                          pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text('${(e.value as num).toDouble().toStringAsFixed(2)} р.', style: pw.TextStyle(font: ttf, fontSize: 10), textAlign: pw.TextAlign.right)),
                        ],
                      )),
                    ],
                  ),
                  pw.SizedBox(height: 14),
                ],

                // Текст
                if (textContent != null && textContent.isNotEmpty) ...[
                  pw.Divider(),
                  pw.SizedBox(height: 8),
                  pw.Text(textContent, style: pw.TextStyle(font: ttf, fontSize: 10, lineSpacing: 4)),
                ],
              ],
            );
          },
        ),
      );
    }

    final fileName = notices.length == 1
        ? 'notice_${notices[0]['account_number'] ?? 'debt'}_${DateTime.now().millisecondsSinceEpoch}.pdf'
        : 'notices_${notices.length}_${DateTime.now().millisecondsSinceEpoch}.pdf';
    return (bytes: await pdf.save(), fileName: fileName);
  }

  Future<File> _generatePdfForNotices(List<Map<String, dynamic>> notices) async {
    final generated = await _generatePdfBytesForNotices(notices);
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/${generated.fileName}');
    await file.writeAsBytes(generated.bytes);
    return file;
  }

  pw.Widget _pdfInfoRow(String label, String value, pw.Font ttf) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(width: 120, child: pw.Text(label, style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700))),
          pw.Expanded(child: pw.Text(value, style: pw.TextStyle(font: ttf, fontSize: 10, fontWeight: pw.FontWeight.bold))),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  //  МАССОВЫЕ ДЕЙСТВИЯ
  // ═══════════════════════════════════════════════════════════════════

  Rect _shareOrigin() {
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final size = box.size;
      return Rect.fromCenter(
        center: box.localToGlobal(Offset(size.width / 2, size.height / 2)),
        width: 1,
        height: 1,
      );
    }
    return const Rect.fromLTWH(0, 0, 1, 1);
  }

  Future<void> _exportSinglePdf(Map<String, dynamic> n) async {
    try {
      if (kIsWeb) {
        final generated = await _generatePdfBytesForNotices([n]);
        await FileExportHelper.exportBytes(
          bytes: generated.bytes,
          fileName: generated.fileName,
          mimeType: 'application/pdf',
          subject: 'Уведомление — ${n['fio'] ?? ''}',
        );
        return;
      }
      final file = await _generatePdfForNotices([n]);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: 'Уведомление — ${n['fio'] ?? ''}',
          sharePositionOrigin: _shareOrigin(),
        ),
      );
    } catch (e) {
      if (mounted) _showSnack('❌ Ошибка PDF: $e', AppTheme.red(context));
    }
  }

  Future<void> _exportSelectedPdf() async {
    if (_selectedIds.isEmpty) return;
    try {
      if (kIsWeb) {
        final generated = await _generatePdfBytesForNotices(_selectedNotices);
        await FileExportHelper.exportBytes(
          bytes: generated.bytes,
          fileName: generated.fileName,
          mimeType: 'application/pdf',
          subject: 'Уведомления о задолженности (${_selectedIds.length})',
        );
        return;
      }
      final file = await _generatePdfForNotices(_selectedNotices);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: 'Уведомления о задолженности (${_selectedIds.length})',
          sharePositionOrigin: _shareOrigin(),
        ),
      );
    } catch (e) {
      if (mounted) _showSnack('❌ Ошибка PDF: $e', AppTheme.red(context));
    }
  }

  Future<void> _shareSelectedPdf() async {
    if (_selectedIds.isEmpty) return;
    try {
      if (kIsWeb) {
        final generated = await _generatePdfBytesForNotices(_selectedNotices);
        await FileExportHelper.exportBytes(
          bytes: generated.bytes,
          fileName: generated.fileName,
          mimeType: 'application/pdf',
          subject: 'Уведомления (${_selectedIds.length})',
        );
        return;
      }
      final file = await _generatePdfForNotices(_selectedNotices);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: 'Уведомления (${_selectedIds.length})',
          sharePositionOrigin: _shareOrigin(),
        ),
      );
    } catch (e) {
      if (mounted) _showSnack('❌ Ошибка: $e', AppTheme.red(context));
    }
  }

  Future<void> _shareSingleWhatsApp(Map<String, dynamic> n) async {
    try {
      final phone = (n['phone'] as String?)?.replaceAll(RegExp(r'[^0-9]'), '') ?? '';
      if (kIsWeb) {
        final generated = await _generatePdfBytesForNotices([n]);
        await FileExportHelper.exportBytes(
          bytes: generated.bytes,
          fileName: generated.fileName,
          mimeType: 'application/pdf',
          subject: 'Уведомление — ${n['fio'] ?? ''}',
        );
        if (phone.isNotEmpty) {
          final debt = (n['debt_amount'] as num?)?.toDouble() ?? 0;
          final text = 'Уведомление о задолженности: ${n['fio'] ?? ''}, долг ${debt.toStringAsFixed(2)} ₽';
          final waUrl = Uri.parse('https://wa.me/$phone?text=${Uri.encodeComponent(text)}');
          if (await canLaunchUrl(waUrl)) {
            await launchUrl(waUrl, mode: LaunchMode.externalApplication);
          }
        }
        return;
      }
      final file = await _generatePdfForNotices([n]);
      
      // Пробуем через share_plus с файлом — WhatsApp подхватит
      if (phone.isNotEmpty) {
        // Сначала шарим файл, потом предлагаем текст для WhatsApp
        final debt = (n['debt_amount'] as num?)?.toDouble() ?? 0;
        final text = 'Уведомление о задолженности: ${n['fio'] ?? ''}, долг ${debt.toStringAsFixed(2)} ₽';
        final waUrl = Uri.parse('https://wa.me/$phone?text=${Uri.encodeComponent(text)}');
        
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path)],
            subject: 'Уведомление о задолженности',
            text: text,
            sharePositionOrigin: _shareOrigin(),
          ),
        );
        
        // Также пробуем открыть WhatsApp с текстом
        if (await canLaunchUrl(waUrl)) {
          await launchUrl(waUrl, mode: LaunchMode.externalApplication);
        }
      } else {
        // Без номера — просто шарим PDF через системный диалог
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path)],
            subject: 'Уведомление — ${n['fio'] ?? ''}',
            sharePositionOrigin: _shareOrigin(),
          ),
        );
      }
    } catch (e) {
      if (mounted) _showSnack('❌ Ошибка WhatsApp: $e', AppTheme.red(context));
    }
  }

  Future<void> _shareSelectedWhatsApp() async {
    if (_selectedIds.isEmpty) return;
    try {
      if (kIsWeb) {
        final generated = await _generatePdfBytesForNotices(_selectedNotices);
        await FileExportHelper.exportBytes(
          bytes: generated.bytes,
          fileName: generated.fileName,
          mimeType: 'application/pdf',
          subject: 'Уведомления о задолженности',
        );
        return;
      }
      final file = await _generatePdfForNotices(_selectedNotices);
      final totalDebt = _selectedNotices.fold<double>(0, (s, n) => s + ((n['debt_amount'] as num?)?.toDouble() ?? 0));
      final text = 'Уведомления о задолженности (${_selectedIds.length} шт.), общий долг: ${totalDebt.toStringAsFixed(2)} ₽';
      
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: 'Уведомления о задолженности',
          text: text,
          sharePositionOrigin: _shareOrigin(),
        ),
      );
    } catch (e) {
      if (mounted) _showSnack('❌ Ошибка: $e', AppTheme.red(context));
    }
  }

  Future<void> _massDelete() async {
    if (_selectedIds.isEmpty) return;
    final count = _selectedIds.length;
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить $count уведомлений?',
      message: 'Это действие нельзя отменить. Будет удалено $count уведомлений.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_sweep_rounded,
    );
    if (!ok) return;

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.delete('/debt-notices/mass-delete', data: {
        'ids': _selectedIds.toList(),
      });
      final deleted = resp.data?['deleted'] ?? 0;
      if (mounted) _showSnack('🗑 Удалено $deleted уведомлений', AppTheme.green(context));
      _exitSelectionMode();
      _load();
    } catch (e) {
      if (mounted) _showSnack('❌ $e', AppTheme.red(context));
    }
  }

  // ═══════════════════════════════════════════════════════════════════
  //  СУЩЕСТВУЮЩИЕ МЕТОДЫ (обновлённые)
  // ═══════════════════════════════════════════════════════════════════

  Future<void> _massCreate() async {
    DateTime period = DateTime(DateTime.now().year, DateTime.now().month, 1);
    String noticeType = 'warning';
    final minDebtCtrl = TextEditingController(text: '100');

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, ss) => AlertDialog(
          icon: IosSquircleIcon(icon: Icons.flash_on_rounded, color: AppTheme.orange(ctx), size: 46),
          title: const Text('Массовое формирование'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Будут созданы уведомления для всех должников за выбранный период.', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
                onTap: () async {
                  final d = await showMonthYearPickerDialog(
                    context: ctx,
                    initialDate: period,
                    firstYear: 2020,
                    lastYear: 2100,
                    title: 'Период уведомлений',
                  );
                  if (d != null) ss(() => period = DateTime(d.year, d.month, 1));
                },
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Период', isDense: true, prefixIcon: Icon(Icons.calendar_month_rounded, size: 19)),
                  child: Text(_formatPeriod(period)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(controller: minDebtCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Мин. долг (₽)', isDense: true, prefixIcon: Icon(Icons.money_off_rounded, size: 19))),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: noticeType,
                decoration: const InputDecoration(labelText: 'Тип уведомления', isDense: true, prefixIcon: Icon(Icons.mail_rounded, size: 19)),
                items: typeLabels.entries.map((e) => DropdownMenuItem(value: e.key, child: Row(children: [
                  Icon(typeIcons[e.key], size: 18, color: _typeColor(ctx, e.key)),
                  const SizedBox(width: 8), Text(e.value),
                ]))).toList(),
                onChanged: (v) => ss(() => noticeType = v!),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.flash_on_rounded),
              label: const Text('Сформировать'),
            ),
          ],
        ),
      ),
    );
    if (result != true) return;

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.post('/debt-notices/mass-create', data: {
        'period_date': period.toIso8601String().substring(0, 10),
        'min_debt': double.tryParse(minDebtCtrl.text) ?? 100,
        'notice_type': noticeType,
      });
      if (mounted) {
        final created = resp.data?['created'] ?? 0;
        final total = resp.data?['total_debt'] ?? 0;
        _showSnack('✅ Создано $created уведомлений на сумму ${total.toStringAsFixed(2)} ₽', AppTheme.green(context));
      }
      _load();
    } catch (e) {
      if (mounted) _showSnack('❌ $e', AppTheme.red(context));
    }
  }

  String _formatPeriod(DateTime d) {
    const months = ['', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь', 'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь'];
    return '${months[d.month]} ${d.year}';
  }

  Future<void> _edit(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    String noticeType = (existing?['notice_type'] as String?) ?? 'warning';
    final debtCtrl = TextEditingController(text: existing?['debt_amount']?.toString() ?? '');
    final noteCtrl = TextEditingController(text: existing?['note'] ?? '');
    int? accountId = existing?['account_id'] as int?;
    String accountLabel = existing != null ? '${existing['fio'] ?? ''} (ЛС: ${existing['account_number'] ?? ''})' : 'Выберите ЛС';

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, ss) => AlertDialog(
          title: Text(isNew ? 'Новое уведомление' : 'Редактирование уведомления'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (isNew) ...[
                InkWell(
                  borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
                  onTap: () => _pickAccount(ctx, (id, label, debt) => ss(() {
                    accountId = id;
                    accountLabel = label;
                    if (debt > 0 && debtCtrl.text.isEmpty) {
                      debtCtrl.text = debt.toStringAsFixed(2);
                    }
                  })),
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Лицевой счёт *', isDense: true, prefixIcon: Icon(Icons.person_rounded, size: 19)),
                    child: Text(accountLabel, style: const TextStyle(fontSize: 14), overflow: TextOverflow.ellipsis),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(controller: debtCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Сумма задолженности *', isDense: true, prefixIcon: Icon(Icons.money_off_rounded, size: 19), suffixText: '₽')),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: noticeType,
                decoration: const InputDecoration(labelText: 'Тип', isDense: true),
                items: typeLabels.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
                onChanged: (v) => ss(() => noticeType = v!),
              ),
              const SizedBox(height: 12),
              TextField(controller: noteCtrl, maxLines: 3, decoration: const InputDecoration(labelText: 'Примечание', isDense: true)),
            ])),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(isNew ? 'Создать' : 'Сохранить')),
          ],
        ),
      ),
    );
    if (result != true) return;
    if (isNew && accountId == null) {
      if (mounted) _showSnack('❌ Выберите ЛС', AppTheme.red(context));
      return;
    }
    final debtValue = double.tryParse(debtCtrl.text) ?? 0;
    if (isNew && debtValue <= 0) {
      if (mounted) _showSnack('❌ Укажите сумму задолженности больше 0', AppTheme.red(context));
      return;
    }

    try {
      final dio = ref.read(dioProvider);
      if (isNew) {
        await dio.post('/debt-notices/', data: {
          'account_id': accountId,
          'debt_amount': debtValue,
          'notice_type': noticeType,
          'issued_date': DateTime.now().toIso8601String().substring(0, 10),
          'note': noteCtrl.text.isEmpty ? null : noteCtrl.text,
        });
      } else {
        await dio.put('/debt-notices/${existing['id']}', data: {
          'notice_type': noticeType,
          'note': noteCtrl.text.isEmpty ? null : noteCtrl.text,
        });
      }
      if (mounted) _showSnack(isNew ? '✅ Уведомление создано' : '✅ Обновлено', AppTheme.green(context));
      _load();
    } catch (e) {
      if (mounted) _showSnack('❌ $e', AppTheme.red(context));
    }
  }

  Future<void> _updateStatus(int id, String status) async {
    try {
      final dio = ref.read(dioProvider);
      await dio.put('/debt-notices/$id', data: {
        'status': status,
        if (status == 'sent') 'sent_date': DateTime.now().toIso8601String().substring(0, 10),
      });
      if (mounted) _showSnack('✅ Статус: ${statusLabels[status] ?? status}', AppTheme.green(context));
      _load();
    } catch (e) {
      if (mounted) _showSnack('❌ $e', AppTheme.red(context));
    }
  }

  Future<void> _pickAccount(BuildContext ctx, void Function(int, String, double) onPick) async {
    if (_isPickerOpen) return;
    _isPickerOpen = true;

    await showDialog(context: ctx, builder: (dlg) {
      return _AccountPickerDialog(
        cachedAccounts: _cachedAccounts,
        dio: ref.read(dioProvider),
        onPick: onPick,
        onAccountsLoaded: (accounts) {
          _cachedAccounts = accounts;
        },
      );
    });

    _isPickerOpen = false;
  }

  Future<void> _delete(int id) async {
    final ok = await showIosConfirmDialog(
      context,
      title: 'Удалить уведомление?',
      message: 'Уведомление о задолженности будет удалено безвозвратно.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!ok) return;
    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/debt-notices/$id');
      if (mounted) _showSnack('🗑 Удалено', AppTheme.green(context));
      _load();
    } catch (e) {
      if (mounted) _showSnack('❌ $e', AppTheme.red(context));
    }
  }

  void _showSnack(String text, Color bg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), backgroundColor: bg));
  }
}

// ═══════════════════════════════════════════════════════════════════
//  ДИАЛОГ ВЫБОРА ЛС — открывается мгновенно, загрузка внутри
// ═══════════════════════════════════════════════════════════════════

class _AccountPickerDialog extends StatefulWidget {
  final List<Map<String, dynamic>>? cachedAccounts;
  final dynamic dio;
  final void Function(int, String, double) onPick;
  final void Function(List<Map<String, dynamic>>) onAccountsLoaded;

  const _AccountPickerDialog({
    required this.cachedAccounts,
    required this.dio,
    required this.onPick,
    required this.onAccountsLoaded,
  });

  @override
  State<_AccountPickerDialog> createState() => _AccountPickerDialogState();
}

class _AccountPickerDialogState extends State<_AccountPickerDialog> {
  List<Map<String, dynamic>>? _accounts;
  List<Map<String, dynamic>> _filtered = [];
  bool _isLoading = true;
  String? _error;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    if (widget.cachedAccounts != null) {
      _accounts = widget.cachedAccounts;
      _filtered = _accounts!;
      _isLoading = false;
      // Фокус на поиске после build
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _searchFocus.requestFocus();
      });
    } else {
      _loadAccounts();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    try {
      final resp = await widget.dio.get('/accounts/', queryParameters: {'limit': 10000});
      if (resp.statusCode == 200 && mounted) {
        final accounts = (resp.data as List).cast<Map<String, dynamic>>();
        widget.onAccountsLoaded(accounts);
        setState(() {
          _accounts = accounts;
          _filtered = accounts;
          _isLoading = false;
        });
        // Фокус на поиске
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _searchFocus.requestFocus();
        });
      }
    } catch (e) {
      if (mounted) setState(() { _error = '$e'; _isLoading = false; });
    }
  }

  void _onSearch(String q) {
    final accounts = _accounts;
    if (accounts == null) return;

    final terms = q.toLowerCase().split(RegExp(r'[\s,;.]+'))
        .where((t) => t.isNotEmpty).toList();

    setState(() => _filtered = accounts.where((a) {
      final addr = (a['address'] as String? ?? '').toLowerCase();
      final haystack = '${a['fio']} ${a['account_number']} $addr'.toLowerCase();

      final houseMatch = RegExp(r'д\.\s*(\S+)').firstMatch(addr);
      final aptMatch = RegExp(r'кв\.\s*(\S+)').firstMatch(addr);
      final houseNum = houseMatch?.group(1)?.replaceAll(',', '') ?? '';
      final aptNum = aptMatch?.group(1)?.replaceAll(',', '') ?? '';

      final numTerms = <String>[];
      final textTerms = <String>[];
      for (final t in terms) {
        if (RegExp(r'^\d+$').hasMatch(t)) {
          numTerms.add(t);
        } else {
          textTerms.add(t);
        }
      }

      for (final t in textTerms) {
        if (!haystack.contains(t)) return false;
      }

      if (numTerms.length == 1) {
        final n = numTerms[0];
        if (houseNum != n && aptNum != n && !(a['account_number']?.toString().contains(n) ?? false)) {
          return false;
        }
      } else if (numTerms.length >= 2) {
        if (houseNum != numTerms[0]) return false;
        if (aptNum != numTerms[1]) return false;
      }

      return true;
    }).toList());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Выбор ЛС'),
      content: SizedBox(
        width: 400,
        height: 400,
        child: _isLoading
            ? const Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Загрузка списка ЛС...', style: TextStyle(fontSize: 13)),
                ]),
              )
            : _error != null
                ? Center(child: Text('Ошибка: $_error', style: TextStyle(color: AppTheme.red(context))))
                : Column(children: [
                    IosSearchBar(
                      controller: _searchCtrl,
                      focusNode: _searchFocus,
                      hintText: 'Поиск (ФИО, адрес, дом, кв)...',
                      onChanged: _onSearch,
                      onClear: () => _onSearch(''),
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '${_filtered.length} из ${_accounts?.length ?? 0}',
                        style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Expanded(child: ListView.builder(
                      itemCount: _filtered.length,
                      itemBuilder: (_, i) {
                        final a = _filtered[i];
                        return ListTile(
                          dense: true,
                          title: Text('${a['fio'] ?? ''} (ЛС: ${a['account_number'] ?? ''})', style: const TextStyle(fontSize: 13)),
                          subtitle: Text(a['address'] ?? '', style: const TextStyle(fontSize: 11)),
                          onTap: () async {
                            Navigator.pop(context);
                            double debt = 0;
                            try {
                              final pdResp = await widget.dio.get('/payment-documents/', queryParameters: {
                                'account_id': a['id'],
                                'limit': 1,
                              });
                              if (pdResp.statusCode == 200) {
                                final docs = pdResp.data is List ? pdResp.data as List : (pdResp.data['items'] ?? []) as List;
                                if (docs.isNotEmpty) {
                                  final doc = docs.last as Map<String, dynamic>;
                                  debt = [
                                    'debt_heating_end', 'debt_hot_water_end', 'debt_maintenance_end',
                                    'debt_waste_end', 'debt_odn_electricity_end', 'debt_odn_water_end',
                                  ].fold<double>(0, (sum, key) => sum + ((doc[key] as num?)?.toDouble() ?? 0));
                                }
                              }
                            } catch (_) {}
                            widget.onPick(a['id'] as int, '${a['fio']} (ЛС: ${a['account_number']})', debt);
                          },
                        );
                      },
                    )),
                  ]),
      ),
    );
  }
}
