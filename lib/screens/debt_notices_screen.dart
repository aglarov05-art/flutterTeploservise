import 'package:universal_io/universal_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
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
import '../utils/safe_filename.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/legal_case_badge.dart';
import '../widgets/legal_case_sheet.dart';
import '../widgets/month_year_picker_dialog.dart';
import 'announcements_management_screen.dart';
import 'debt_recovery_guide_screen.dart';
import 'whatsapp_broadcast_screen.dart' if (dart.library.js_interop) 'web_modules.dart' show WhatsappBroadcastScreen;
import '../utils/directory_search.dart';

const _serviceLabels = {
  'heating': 'Отопление',
  'hot_water': 'Горячее водоснабжение',
  'maintenance': 'Содержание и ремонт жилья',
  'waste': 'Обращение с ТКО',
  'odn_electricity': 'ОДН (электроэнергия)',
  'odn_water': 'ОДН (водоснабжение)',
  'extra': 'Дополнительные услуги',
};

double? _parseNoticeAmount(String input) {
  final text = input.replaceAll(RegExp(r'\s+'), '').replaceAll(',', '.');
  if (!RegExp(r'^\d+(?:\.\d{1,2})?$').hasMatch(text)) return null;
  final amount = double.tryParse(text);
  return amount != null && amount < 1e15 ? amount : null;
}

// Платёжный документ могли изменить после создания уведомления.
// В печать и карточку выводим только согласованную с суммой разбивку.
Map<String, num> _noticeBreakdown(Map<String, dynamic> notice) {
  final raw = notice['debt_breakdown'] as Map<String, dynamic>? ?? {};
  final lines = <String, num>{
    for (final entry in raw.entries)
      if (entry.value is num && entry.value != 0) entry.key: entry.value as num,
  };
  final total = lines.values.fold<int>(0, (s, v) => s + (v * 100).round());
  final debt = notice['debt_amount'] as num? ?? 0;
  return total == (debt * 100).round() ? lines : const {};
}

String _noticeServiceLabel(MapEntry<String, num> entry) {
  final label = _serviceLabels[entry.key] ?? entry.key;
  return entry.value < 0 ? '$label (переплата)' : label;
}

String _formatPeriod(DateTime d) {
  const months = ['', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь', 'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь'];
  return '${months[d.month]} ${d.year}';
}

String _periodText(Map<String, dynamic> n) {
  final from = DateTime.tryParse(n['period_from'] as String? ?? '');
  final to = DateTime.tryParse(n['period_to'] as String? ?? '');
  if (from != null && to != null && (from.year != to.year || from.month != to.month)) {
    return '${_formatPeriod(from)} — ${_formatPeriod(to)}';
  }
  if (to != null) return _formatPeriod(to);
  if (from != null) return 'с ${_formatPeriod(from)}';
  return '—';
}

/// Каждый документ начинается с отдельного листа, длинный текст продолжается на следующем.
Future<({Uint8List bytes, String fileName})> generateDebtNoticesPdf(
    List<Map<String, dynamic>> notices) async {
  // Загружаем кириллический шрифт
  final fontData = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
  final ttf = pw.Font.ttf(fontData);
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));

  final pdf = pw.Document(
    theme: pw.ThemeData.withFont(base: ttf, bold: bold),
  );

  for (final n in notices) {
    final type = n['notice_type'] as String? ?? 'warning';
    final debt = (n['debt_amount'] as num?)?.toDouble() ?? 0;
    final breakdown = _noticeBreakdown(n);
    final title = switch (type) {
      'warning' => 'УВЕДОМЛЕНИЕ О ЗАДОЛЖЕННОСТИ',
      'pretrial' => 'ДОСУДЕБНАЯ ПРЕТЕНЗИЯ',
      _ => 'УВЕДОМЛЕНИЕ О ПОДГОТОВКЕ ОБРАЩЕНИЯ В СУД',
    };
    var textContent = (n['text_content'] as String? ?? '').trim();
    if (textContent.startsWith('$title\n') || textContent == title) {
      textContent = textContent.substring(title.length).trimLeft();
    }
    final issued = DateTime.tryParse(n['issued_date'] as String? ?? '');

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        theme: pw.ThemeData.withFont(base: ttf, bold: bold),
        build: (context) => [
          // Заголовок
          pw.Center(
            child: pw.Text(
              title,
              style: pw.TextStyle(font: bold, fontSize: 16),
            ),
          ),
          pw.SizedBox(height: 6),
          pw.Center(
            child: pw.Text(
              issued == null ? '—' : 'от ${DateFormat('dd.MM.yyyy').format(issued)}',
              style: pw.TextStyle(font: ttf, fontSize: 10, color: PdfColors.grey700),
            ),
          ),
          pw.SizedBox(height: 20),
          pw.Divider(thickness: 1.5),
          pw.SizedBox(height: 14),

          // Данные
          if (!textContent.contains('Кому:') && !textContent.contains('Должник:'))
            _pdfInfoRow('Получатель:', n['fio'] ?? '—', ttf),
          _pdfInfoRow('Лицевой счёт:', n['account_number'] ?? '—', ttf),
          if (!textContent.contains('Адрес:'))
            _pdfInfoRow('Адрес:', n['address'] ?? '—', ttf),
          if (!textContent.contains('Период задолженности:') && !textContent.contains('Расчётный период:'))
            _pdfInfoRow('Период:', _periodText(n), ttf),
          pw.SizedBox(height: 14),

          // Сумма
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('ОБЩАЯ ЗАДОЛЖЕННОСТЬ:', style: pw.TextStyle(font: bold, fontSize: 13)),
              pw.Text('${debt.toStringAsFixed(2).replaceAll('.', ',')} руб.', style: pw.TextStyle(font: bold, fontSize: 13)),
            ],
          ),
          pw.SizedBox(height: 12),

          // Разбивка для pretrial и court
          if (type != 'warning' && breakdown.isNotEmpty &&
              !textContent.contains('Разбивка по услугам:')) ...[
            pw.Text('Разбивка по услугам:', style: pw.TextStyle(font: bold, fontSize: 11)),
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
                    pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text('Услуга', style: pw.TextStyle(font: bold, fontSize: 10))),
                    pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text('Долг', style: pw.TextStyle(font: bold, fontSize: 10), textAlign: pw.TextAlign.right)),
                  ],
                ),
                ...breakdown.entries.map((e) => pw.TableRow(
                  children: [
                    pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text(_noticeServiceLabel(e), style: pw.TextStyle(font: ttf, fontSize: 10))),
                    pw.Padding(padding: const pw.EdgeInsets.all(6), child: pw.Text('${e.value.toStringAsFixed(2).replaceAll('.', ',')} р.', style: pw.TextStyle(font: ttf, fontSize: 10), textAlign: pw.TextAlign.right)),
                  ],
                )),
              ],
            ),
            pw.SizedBox(height: 14),
          ],

          // Текст
          if (textContent.isNotEmpty) ...[
            pw.Divider(),
            pw.SizedBox(height: 8),
            pw.Text(
              textContent,
              overflow: pw.TextOverflow.span,
              style: pw.TextStyle(font: ttf, fontSize: 11, lineSpacing: 2),
            ),
          ],
        ],
      ),
    );
  }

  final fileName = notices.length == 1
      ? 'notice_${notices[0]['account_number'] ?? 'debt'}_${DateTime.now().millisecondsSinceEpoch}.pdf'
      : 'notices_${notices.length}_${DateTime.now().millisecondsSinceEpoch}.pdf';
  return (bytes: await pdf.save(), fileName: safeFileName(fileName));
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

/// Экран уведомлений о задолженности — переработанный.
/// Разные шаблоны карточек по типам, массовые операции, PDF, WhatsApp.
class DebtNoticesScreen extends ConsumerStatefulWidget {
  const DebtNoticesScreen({super.key});

  @override
  ConsumerState<DebtNoticesScreen> createState() => _DebtNoticesScreenState();
}

class _DebtNoticesScreenState extends ConsumerState<DebtNoticesScreen>
    with RealtimeScreenMixin<DebtNoticesScreen> {
  static const int _pageSize = 500;
  List<Map<String, dynamic>> _notices = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  String? _error;
  String? _loadMoreError;
  String? _filterType;
  String? _filterStatus;

  // ── Кэш аккаунтов (загружается 1 раз) ──
  List<Map<String, dynamic>>? _cachedAccounts;
  bool _isPickerOpen = false;

  // ── Режим множественного выбора ──
  bool _selectionMode = false;
  final Set<int> _selectedIds = {};
  int _request = 0;
  int _accountsRequest = 0;
  bool _refreshing = false;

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
        'resident_announcement',
      },
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) => e.matchesEntity('account'))) {
          _preloadAccounts();
        }
        final onlyPatchable = !_refreshing && _notices.length < 500 && events.isNotEmpty &&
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
    final request = ++_accountsRequest;
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/accounts/', queryParameters: {'limit': _accountPickerPageSize});
      if (resp.statusCode == 200 && mounted && request == _accountsRequest) {
        _cachedAccounts = (resp.data as List).cast<Map<String, dynamic>>();
      }
    } catch (_) {}
  }

  Future<void> _load({bool silent = false, bool append = false}) async {
    if (append && (_isLoadingMore || _isLoading || !_hasMore)) return;
    final request = ++_request;
    _refreshing = true;
    if (!silent && !append) {
      setState(() {
        _isLoading = true;
        _isLoadingMore = false;
        _error = null;
        _loadMoreError = null;
      });
    } else if (append) {
      setState(() {
        _isLoadingMore = true;
        _loadMoreError = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final params = <String, dynamic>{
        'skip': append ? _notices.length : 0,
        'limit': _pageSize,
      };
      if (_filterType != null) params['notice_type'] = _filterType;
      if (_filterStatus != null) params['status'] = _filterStatus;
      final resp = await dio.get('/debt-notices/', queryParameters: params);
      if (!mounted || request != _request) return;
      if (resp.statusCode == 200) {
        final page = (resp.data as List).cast<Map<String, dynamic>>();
        setState(() {
          _error = null;
          _loadMoreError = null;
          if (append) {
            final existingIds = _notices.map((n) => n['id']).toSet();
            final deduped =
                page.where((n) => !existingIds.contains(n['id'])).toList();
            _notices = [..._notices, ...deduped];
            _hasMore = page.length >= _pageSize && deduped.isNotEmpty;
          } else {
            _notices = page;
            _hasMore = page.length >= _pageSize;
          }
          RealtimeListPatcher.pruneSelection<int, Map<String, dynamic>>(
            _selectedIds,
            _notices,
            (n) => n['id'] as int?,
          );
          if (_selectedIds.isEmpty) _selectionMode = false;
        });
      }
    } catch (e) {
      if (!mounted || request != _request) return;
      if (append) {
        setState(() => _loadMoreError = '$e');
      } else if (!silent || _notices.isEmpty) {
        setState(() => _error = '$e');
      }
    }
    _refreshing = false;
    if (mounted && request == _request) {
      setState(() {
        _isLoading = false;
        _isLoadingMore = false;
      });
    }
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
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    dragDevices: const {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                      PointerDeviceKind.stylus,
                      PointerDeviceKind.invertedStylus,
                    },
                  ),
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
              ),
              if (_selectionMode && _selectedIds.isNotEmpty) _buildSelectionSummary(theme),
              if (!_selectionMode) _buildGuideBanner(theme),
              Expanded(child: _buildBody(theme)),
            ],
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildNormalAppBar(ThemeData theme) {
    final canSendAnnouncements = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.announcementCreate);
    final compact = MediaQuery.sizeOf(context).width < 660;
    final actions = <Widget>[
        IosCircleIconButton(
          key: const Key('debt_notices_guide_btn'),
          icon: Icons.menu_book_rounded,
          iconColor: AppTheme.systemIndigo,
          tooltip: 'Пошаговая инструкция по взысканию',
          onPressed: _openDebtRecoveryGuide,
        ),
        const SizedBox(width: 6),
        if (canSendAnnouncements) ...[
          IosCircleIconButton(
            key: const Key('debt_notices_whatsapp_broadcast_btn'),
            icon: Icons.chat_rounded,
            iconColor: const Color(0xFF25D366),
            tooltip: 'Подготовить рассылку в WhatsApp',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const WhatsappBroadcastScreen(),
                ),
              );
            },
          ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            key: const Key('debt_notices_mass_send_ann_btn'),
            icon: Icons.campaign_rounded,
            iconColor: AppTheme.orange(context),
            tooltip: 'Отправить объявления жильцам',
            onPressed: () => _openMassSendAnnouncementsDialog(),
          ),
          const SizedBox(width: 6),
        ],
        if (_notices.isNotEmpty) ...[
          IosCircleIconButton(
            key: const Key('debt_notices_select_mode_btn'),
            icon: Icons.checklist_rounded,
            tooltip: 'Выбрать несколько',
            onPressed: () => setState(() => _selectionMode = true),
          ),
          const SizedBox(width: 6),
        ],
        IosCircleIconButton(
          icon: Icons.flash_on_rounded,
          tooltip: compact ? 'Сформировать уведомления за период' : 'Массовое формирование',
          onPressed: _massCreate,
        ),
        const SizedBox(width: 6),
    ];
    return AppBar(
      titleSpacing: compact ? 4 : null,
      title: compact
          ? const Text('Уведомления о задолженности',
              style: TextStyle(fontSize: 16, height: 1.15), maxLines: 2)
          : const Text('Уведомления о задолженности'),
      actions: [
        if (!compact) ...actions,
        IosCircleIconButton(
          icon: Icons.add_rounded,
          tooltip: 'Создать',
          onPressed: () => _edit(null),
        ),
        if (compact)
          PopupMenuButton<VoidCallback>(
            tooltip: 'Действия с уведомлениями',
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              for (final button in actions.whereType<IosCircleIconButton>())
                PopupMenuItem<VoidCallback>(
                  key: button.key,
                  value: button.onPressed,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(button.icon, color: button.iconColor),
                    title: Text(button.tooltip!),
                  ),
                ),
            ],
          )
        else
          const SizedBox(width: 12),
      ],
    );
  }

  PreferredSizeWidget _buildSelectionAppBar(ThemeData theme) {
    final canSendAnnouncements = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.announcementCreate);
    final compact = MediaQuery.sizeOf(context).width < 520;
    void openBroadcast() {
      final accountIds = _notices
          .where((n) => _selectedIds.contains(n['id']))
          .map((n) => (n['account_id'] as num?)?.toInt())
          .whereType<int>()
          .toSet()
          .toList();
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => WhatsappBroadcastScreen(
            initialAccountIds:
                accountIds.isNotEmpty ? accountIds : null,
          ),
        ),
      );
    }
    return AppBar(
      leading: Center(
        child: IosCircleIconButton(
          icon: Icons.close_rounded,
          tooltip: 'Отмена',
          onPressed: _exitSelectionMode,
        ),
      ),
      title: Text(
        _hasMore
            ? '${_selectedIds.length} из ${_notices.length} загр.'
            : '${_selectedIds.length} выбрано',
      ),
      actions: [
        IosCircleIconButton(
          icon: _selectedIds.length == _notices.length
              ? Icons.deselect_rounded
              : Icons.select_all_rounded,
          tooltip: _selectedIds.length == _notices.length
              ? 'Снять все'
              : (_hasMore
                  ? 'Выбрать все загруженные (${_notices.length})'
                  : 'Выбрать все'),
          onPressed: _selectAll,
        ),
        if (!compact && canSendAnnouncements) ...[
          const SizedBox(width: 6),
          IosCircleIconButton(
            key: const Key('debt_notices_selected_whatsapp_btn'),
            icon: Icons.chat_rounded,
            iconColor: const Color(0xFF25D366),
            tooltip: 'Отправить выбранным в WhatsApp',
            onPressed: _selectedIds.isEmpty ? null : openBroadcast,
          ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            key: const Key('debt_notices_selected_send_ann_btn'),
            icon: Icons.campaign_rounded,
            iconColor: AppTheme.orange(context),
            tooltip: 'Отправить объявление выбранным жильцам',
            onPressed: _selectedIds.isEmpty
                ? null
                : () => _openMassSendAnnouncementsDialog(
                      preselectedIds: _selectedIds.toList(),
                    ),
          ),
        ],
        const SizedBox(width: 6),
        if (!compact) IosCircleIconButton(
          icon: Icons.picture_as_pdf_rounded,
          iconColor: AppTheme.red(context),
          tooltip: 'Экспорт PDF',
          onPressed: _selectedIds.isEmpty ? null : () => _exportSelectedPdf(),
        ),
        const SizedBox(width: 6),
        IosCirclePopupMenuButton<String>(
          icon: Icons.more_horiz_rounded,
          tooltip: 'Ещё',
          enabled: _selectedIds.isNotEmpty,
          onSelected: (v) {
            if (v == 'broadcast') openBroadcast();
            if (v == 'export') _exportSelectedPdf();
            if (v == 'send_announcements') {
              _openMassSendAnnouncementsDialog(
                preselectedIds: _selectedIds.toList(),
              );
            }
            if (v == 'whatsapp') _shareSelectedWhatsApp();
            if (v == 'share') _shareSelectedPdf();
            if (v == 'delete') _massDelete();
          },
          itemBuilder: (_) => [
            if (compact && canSendAnnouncements)
              const PopupMenuItem(
                key: Key('debt_notices_selected_whatsapp_btn'),
                value: 'broadcast',
                child: Text('Подготовить рассылку в WhatsApp'),
              ),
            if (compact)
              const PopupMenuItem(value: 'export', child: Text('Экспорт PDF')),
            if (canSendAnnouncements)
              PopupMenuItem(
                value: 'send_announcements',
                child: ListTile(
                  leading: Icon(Icons.campaign_rounded,
                      color: AppTheme.orange(context), size: 20),
                  title: const Text('Отправить объявление жильцам'),
                ),
              ),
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

  void _openDebtRecoveryGuide() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const DebtRecoveryGuideScreen()),
    );
  }

  Widget _buildGuideBanner(ThemeData theme) {
    final cs = theme.colorScheme;
    final indigo = AppTheme.systemIndigo;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: IosGlassCard(
        key: const Key('debt_notices_guide_banner'),
        tintColor: indigo,
        onTap: _openDebtRecoveryGuide,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.menu_book_rounded,
              color: indigo,
              size: 34,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Инструкция для новичка: от долга до суда и ФССП',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '7 шагов, чек-лист документов, судебная практика и где всё скачать в приложении',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withAlpha(165),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              color: indigo,
              size: 22,
            ),
          ],
        ),
      ),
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
    final selected = _filterType == type && (type != null || _filterStatus == null);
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
        onSelected: (_) {
          setState(() {
            _filterType = selected ? null : type;
            if (type == null) _filterStatus = null;
          });
          _load();
        },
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
      final filtered = _filterType != null || _filterStatus != null;
      return SingleChildScrollView(child: filtered
          ? IosEmptyState(
              icon: Icons.search_off_rounded,
              title: 'Нет уведомлений по фильтрам',
              action: TextButton(
                onPressed: () {
                  _filterType = null;
                  _filterStatus = null;
                  _load();
                },
                child: const Text('Сбросить фильтры'),
              ),
            )
          : IosEmptyState(
        icon: Icons.mark_email_read_rounded,
        iconColor: AppTheme.accent(context),
        title: 'Нет уведомлений',
        subtitle: 'Сформируйте уведомления должникам массово или создайте вручную',
        action: FilledButton.icon(
          onPressed: _massCreate,
          icon: const Icon(Icons.flash_on_rounded, size: 18),
          label: const Text('Массовое формирование'),
        ),
      ));
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        itemCount: _notices.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          if (i >= _notices.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                children: [
                  Text(
                    'Загружено ${_notices.length} — ниже могут быть ещё уведомления',
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (_loadMoreError != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      _loadMoreError!,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.red(context),
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    key: const Key('debt_notices_load_more_btn'),
                    onPressed: _isLoadingMore ? null : () => _load(append: true),
                    icon: _isLoadingMore
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.expand_more_rounded, size: 18),
                    label:
                        Text(_isLoadingMore ? 'Загрузка…' : 'Загрузить ещё'),
                  ),
                ],
              ),
            );
          }
          return _buildNoticeCard(_notices[i], theme);
        },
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
    final canSendAnnouncements = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.announcementCreate);
    final activeAnn = n['active_announcement'] is Map
        ? (n['active_announcement'] as Map).cast<String, dynamic>()
        : null;
    final annSeen = activeAnn?['seen'] == true;

    final compact = MediaQuery.sizeOf(context).width < 600;
    final details = Column(
      crossAxisAlignment: compact ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: [
        Text(
          '${debt.toStringAsFixed(2)} ₽',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: red),
        ),
        const SizedBox(height: 3),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            IosStatusPill(label: n['notice_type_label'] ?? type, color: color),
            IosStatusPill(label: n['status_label'] ?? status, color: stColor),
          ],
        ),
      ],
    );

    final header = Row(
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
                  maxLines: compact ? 2 : 1, overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  'ЛС: ${n['account_number'] ?? ''} · ${n['address'] ?? ''}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(140)),
                  maxLines: compact ? 2 : 1, overflow: TextOverflow.ellipsis,
                ),
                if (hasVisibleLegalBadge || activeAnn != null) ...[
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (hasVisibleLegalBadge)
                        LegalCaseStatusBadge(
                          legalCase: legalCase,
                          hasCourtDecisionFallback: hasCourtDecision,
                          compact: true,
                          showRecovered: true,
                          onTap: canReadLegal && accId != null
                              ? () => _openLegalCaseForNotice(n)
                              : null,
                        ),
                      if (activeAnn != null)
                        IosStatusPill(
                          label: annSeen ? 'Прочитано жильцом' : 'Объявление активно',
                          color: annSeen
                              ? AppTheme.green(context)
                              : AppTheme.orange(context),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (!compact) details,
          if (!_selectionMode)
            PopupMenuButton<String>(
              padding: EdgeInsets.zero,
              iconSize: 20,
              icon: Icon(Icons.more_horiz_rounded, color: cs.onSurface.withAlpha(150)),
              onSelected: (v) {
                if (v == 'send_announcement') {
                  _openMassSendAnnouncementsDialog(
                    preselectedIds: [n['id'] as int],
                  );
                }
                if (v == 'legal_case') _openLegalCaseForNotice(n);
                if (v == 'edit') _edit(n);
                if (v == 'send') _updateStatus(n['id'] as int, 'sent');
                if (v == 'deliver') _updateStatus(n['id'] as int, 'delivered');
                if (v == 'pdf') _exportSinglePdf(n);
                if (v == 'whatsapp') _shareSingleWhatsApp(n);
                if (v == 'delete') _delete(n['id'] as int);
              },
              itemBuilder: (_) => [
                if (canSendAnnouncements)
                  PopupMenuItem(
                    value: 'send_announcement',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.campaign_rounded,
                        size: 18,
                        color: AppTheme.orange(context),
                      ),
                      title: const Text(
                        'Объявление жильцу',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ),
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
      );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 0),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [header, const SizedBox(height: 6), details],
            )
          : header,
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
    final breakdown = _noticeBreakdown(n);
    final services = breakdown.entries;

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
                        _noticeServiceLabel(e),
                        style: TextStyle(fontSize: 11.5, color: theme.colorScheme.onSurface.withAlpha(170)),
                      ),
                    ),
                    Text(
                      '${e.value.toStringAsFixed(2)} ₽',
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
    final breakdown = _noticeBreakdown(n);
    final totalFromBreakdown = breakdown.values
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
                    'Подготовка обращения в суд',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppTheme.systemPurple),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            _legalRef('Ст. 153, 155 ЖК РФ', 'обязанность оплаты', theme),
            _legalRef('Ч. 14 ст. 155 ЖК РФ', 'начисление пени', theme),
            if ((n['debt_amount'] as num? ?? 0) <= 500000)
              _legalRef('Ст. 121, 122 ГПК РФ', 'судебный приказ', theme),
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
    final breakdown = _noticeBreakdown(n);
    final textContent = n['text_content'] as String?;
    final accId = (n['account_id'] as num?)?.toInt();
    final legalCase = LegalCaseSummary.tryFromDynamic(n['legal_case']);
    final hasCourtDecision = n['has_court_decision'] == true;
    final canReadLegal = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.legalCaseRead);
    final canSendAnnouncements = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.announcementCreate);
    final activeAnn = n['active_announcement'] is Map
        ? (n['active_announcement'] as Map).cast<String, dynamic>()
        : null;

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
                          if (activeAnn != null)
                            _detailRow(
                              'Объявление жильцу',
                              activeAnn['seen'] == true
                                  ? 'Прочитано (просмотров: ${activeAnn['views_count'] ?? 1})'
                                  : 'Активно («${activeAnn['title'] ?? ''}»)',
                              theme,
                            ),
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
                              .map((e) => Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: Row(
                                      children: [
                                        Container(width: 4, height: 16, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
                                        const SizedBox(width: 8),
                                        Expanded(child: Text(_noticeServiceLabel(e), style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurface))),
                                        Text('${e.value.toStringAsFixed(2)} ₽', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: red)),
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
                    if (canSendAnnouncements) ...[
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: const Key('debt_notice_detail_send_ann_btn'),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openMassSendAnnouncementsDialog(
                              preselectedIds: [n['id'] as int],
                            );
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.orange(ctx),
                          ),
                          icon: const Icon(Icons.campaign_rounded, size: 18),
                          label: const Text('Отправить объявление жильцу'),
                        ),
                      ),
                      const SizedBox(height: 10),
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

  Future<File> _generatePdfForNotices(List<Map<String, dynamic>> notices) async {
    final generated = await generateDebtNoticesPdf(notices);
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/${generated.fileName}');
    await file.writeAsBytes(generated.bytes);
    return file;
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
        final generated = await generateDebtNoticesPdf([n]);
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
        final generated = await generateDebtNoticesPdf(_selectedNotices);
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
        final generated = await generateDebtNoticesPdf(_selectedNotices);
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
        final generated = await generateDebtNoticesPdf([n]);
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
        final generated = await generateDebtNoticesPdf(_selectedNotices);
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
  //  МАССОВАЯ ОТПРАВКА ОБЪЯВЛЕНИЙ ЖИЛЬЦАМ (ЧЕРЕЗ RESIDENT ANNOUNCEMENTS)
  // ═══════════════════════════════════════════════════════════════════

  String _defaultAnnouncementTitleForNotices(List<Map<String, dynamic>> list) {
    final types = list.map((n) => (n['notice_type'] as String?) ?? 'warning').toSet();
    if (types.length == 1) {
      final only = types.first;
      if (only == 'pretrial') return 'Досудебное уведомление о задолженности';
      if (only == 'court') return 'Уведомление о подготовке обращения в суд';
      return 'Уведомление о задолженности';
    }
    // В смешанной выборке заголовок подбирает сервер для каждого типа.
    return '';
  }

  String _extractDioError(Object e) {
    if (e is DioException) {
      final d = e.response?.data;
      if (d is Map && d['detail'] != null) return '${d['detail']}';
      return e.message ?? 'Ошибка сети';
    }
    return '$e';
  }

  Future<void> _openMassSendAnnouncementsDialog({
    List<int>? preselectedIds,
  }) async {
    final canSend = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.announcementCreate);
    if (!canSend) {
      _showSnack(
        'Нет прав на создание объявлений жильцам',
        AppTheme.red(context),
      );
      return;
    }

    final isPreselected = preselectedIds != null && preselectedIds.isNotEmpty;
    if (!isPreselected && _notices.isEmpty) {
      final goCreate = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: IosSquircleIcon(
            icon: Icons.campaign_rounded,
            color: AppTheme.orange(ctx),
            size: 46,
          ),
          title: const Text('Нет уведомлений для отправки'),
          content: const Text(
            'Сначала сформируйте уведомления должникам через «Массовое формирование», после чего их можно сразу отправить жильцам как объявления в приложении.',
            style: TextStyle(fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Закрыть'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.flash_on_rounded, size: 18),
              label: const Text('Сформировать сейчас'),
            ),
          ],
        ),
      );
      if (goCreate == true && mounted) {
        await _massCreate(defaultSendAnnouncement: true);
      }
      return;
    }

    final preselectedSet = isPreselected ? preselectedIds.toSet() : const <int>{};
    final preselectedList = isPreselected
        ? _notices.where((n) => preselectedSet.contains(n['id'])).toList()
        : const <Map<String, dynamic>>[];
    final draftList = _notices.where((n) => n['status'] == 'draft').toList();

    final responseData = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _MassSendAnnouncementsDialog(
        dio: ref.read(dioProvider),
        allNotices: _notices,
        draftNotices: draftList,
        preselectedIds: preselectedIds,
        preselectedNotices: preselectedList,
        filterType: _filterType,
        filterStatus: _filterStatus,
        defaultTitleFor: _defaultAnnouncementTitleForNotices,
        extractError: _extractDioError,
      ),
    );

    if (responseData == null || !mounted) return;
    final sentCount = (responseData['sent_count'] as num?)?.toInt() ?? 0;
    final residentsNotified =
        (responseData['residents_notified'] as num?)?.toInt() ?? 0;
    final skippedSent =
        (responseData['skipped_already_sent'] as num?)?.toInt() ?? 0;
    final skippedDup =
        (responseData['skipped_duplicate'] as num?)?.toInt() ?? 0;
    final totalSkipped = skippedSent + skippedDup;

    if (_selectionMode) {
      _exitSelectionMode();
    }
    _load(silent: true);

    final canReadAnnouncements = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.announcementRead);
    final summaryParts = <String>[
      if (residentsNotified > 0) 'жильцов уведомлено live: $residentsNotified',
      if (totalSkipped > 0) 'пропущено: $totalSkipped',
    ];
    final msg = sentCount > 0
        ? '📣 Отправлено объявлений: $sentCount${summaryParts.isNotEmpty ? ' (${summaryParts.join(', ')})' : ''}'
        : 'Новых объявлений не отправлено${totalSkipped > 0 ? ' (пропущено: $totalSkipped)' : ''}';

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor:
            sentCount > 0 ? AppTheme.green(context) : AppTheme.orange(context),
        duration: const Duration(seconds: 5),
        action: (sentCount > 0 && canReadAnnouncements)
            ? SnackBarAction(
                label: 'Объявления',
                textColor: Colors.white,
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const AnnouncementsManagementScreen(),
                    ),
                  );
                },
              )
            : null,
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════
  //  СУЩЕСТВУЮЩИЕ МЕТОДЫ (обновлённые)
  // ═══════════════════════════════════════════════════════════════════

  Future<void> _massCreate({bool defaultSendAnnouncement = false}) async {
    DateTime period = DateTime(DateTime.now().year, DateTime.now().month, 1);
    String noticeType = defaultSendAnnouncement ? 'pretrial' : 'warning';
    final minDebtCtrl = TextEditingController(text: '100');
    String? minDebtError;
    final canSendAnnouncements = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.announcementCreate);
    bool sendAfterCreate = canSendAnnouncements && defaultSendAnnouncement;

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, ss) => AlertDialog(
          scrollable: true,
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
              TextField(
                controller: minDebtCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Мин. долг (₽)',
                  isDense: true,
                  prefixIcon: const Icon(Icons.money_off_rounded, size: 19),
                  errorText: minDebtError,
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: noticeType,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Тип уведомления', isDense: true, prefixIcon: Icon(Icons.mail_rounded, size: 19)),
                items: typeLabels.entries.map((e) => DropdownMenuItem(value: e.key, child: Row(children: [
                  Icon(typeIcons[e.key], size: 18, color: _typeColor(ctx, e.key)),
                  const SizedBox(width: 8), Flexible(child: Text(e.value)),
                ]))).toList(),
                onChanged: (v) => ss(() => noticeType = v!),
              ),
              if (canSendAnnouncements) ...[
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Сразу открыть отправку объявлений жильцам',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  value: sendAfterCreate,
                  onChanged: (v) => ss(() => sendAfterCreate = v),
                ),
              ],
              const SizedBox(height: 12),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: minDebtCtrl,
                builder: (context, amount, _) {
                  final minimum = _parseNoticeAmount(amount.text);
                  if (minimum == null) return const SizedBox.shrink();
                  return Text(
                    '${typeLabels[noticeType]} · ${_formatPeriod(period)}\n'
                    'Все должники с долгом от ${amount.text.trim()} ₽. '
                    '${sendAfterCreate ? 'Далее откроется окно отправки жильцам.' : 'Без отправки жильцам.'}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  );
                },
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton.icon(
              onPressed: () {
                if (_parseNoticeAmount(minDebtCtrl.text) == null) {
                  ss(() => minDebtError = 'Введите сумму от 0 с точностью до копеек');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              icon: const Icon(Icons.flash_on_rounded),
              label: const Text('Сформировать'),
            ),
          ],
        ),
      ),
    );
    if (result != true || !mounted) return;
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.post('/debt-notices/mass-create', data: {
        'period_date': period.toIso8601String().substring(0, 10),
        'min_debt': _parseNoticeAmount(minDebtCtrl.text)!,
        'notice_type': noticeType,
      });
      final created = (resp.data?['created'] as num?)?.toInt() ?? 0;
      final total = (resp.data?['total_debt'] as num?)?.toDouble() ?? 0;
      final createdIds = (resp.data?['notice_ids'] as List?)
              ?.whereType<num>()
              .map((x) => x.toInt())
              .toList() ??
          const <int>[];
      await _load();
      if (!mounted) return;
      if (sendAfterCreate && created > 0 && canSendAnnouncements) {
        await _openMassSendAnnouncementsDialog(
          preselectedIds: createdIds.isNotEmpty ? createdIds : null,
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '✅ Создано $created уведомлений на сумму ${total.toStringAsFixed(2)} ₽',
          ),
          backgroundColor: AppTheme.green(context),
          action: (created > 0 && canSendAnnouncements)
              ? SnackBarAction(
                  label: 'Отправить жильцам',
                  textColor: Colors.white,
                  onPressed: () {
                    _openMassSendAnnouncementsDialog(
                      preselectedIds: createdIds.isNotEmpty ? createdIds : null,
                    );
                  },
                )
              : null,
        ),
      );
    } catch (e) {
      if (mounted) _showSnack('❌ $e', AppTheme.red(context));
    }
  }

  Future<void> _edit(Map<String, dynamic>? existing) async {
    final isNew = existing == null;
    String noticeType = (existing?['notice_type'] as String?) ?? 'warning';
    final debtCtrl = TextEditingController(text: existing?['debt_amount']?.toString() ?? '');
    final noteCtrl = TextEditingController(text: existing?['note'] ?? '');
    int? accountId = existing?['account_id'] as int?;
    String? periodTo = existing?['period_to'] as String?;
    String? debtError;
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
                  onTap: () => _pickAccount(ctx, (id, label, debt, period) => ss(() {
                    accountId = id;
                    accountLabel = label;
                    periodTo = period;
                    debtError = null;
                    debtCtrl.text = debt > 0 ? debt.toStringAsFixed(2) : '';
                  })),
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Лицевой счёт *', isDense: true, prefixIcon: Icon(Icons.person_rounded, size: 19)),
                    child: Text(accountLabel, style: const TextStyle(fontSize: 14), overflow: TextOverflow.ellipsis),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: debtCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Сумма задолженности *',
                  isDense: true,
                  prefixIcon: const Icon(Icons.money_off_rounded, size: 19),
                  suffixText: '₽',
                  errorText: debtError,
                  helperText: periodTo == null ? null : 'Период ПД: ${_periodText({'period_to': periodTo})}',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: noticeType,
                decoration: const InputDecoration(labelText: 'Тип', isDense: true),
                items: typeLabels.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
                onChanged: (v) => ss(() => noticeType = v!),
              ),
              const SizedBox(height: 12),
              if (!isNew)
                const Text(
                  'При изменении суммы или типа текст уведомления будет сформирован заново.',
                  style: TextStyle(fontSize: 12),
                ),
              TextField(controller: noteCtrl, maxLines: 3, decoration: const InputDecoration(labelText: 'Примечание', isDense: true)),
            ])),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton(
              onPressed: () {
                if (isNew && accountId == null) {
                  ss(() => debtError = 'Выберите лицевой счёт');
                  return;
                }
                if ((_parseNoticeAmount(debtCtrl.text) ?? 0) <= 0) {
                  ss(() => debtError = 'Введите сумму больше нуля с точностью до копеек');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: Text(isNew ? 'Создать' : 'Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (result != true) return;
    final debtValue = _parseNoticeAmount(debtCtrl.text)!;

    try {
      final dio = ref.read(dioProvider);
      if (isNew) {
        await dio.post('/debt-notices/', data: {
          'account_id': accountId,
          'period_to': ?periodTo,
          'debt_amount': debtValue,
          'notice_type': noticeType,
          'issued_date': DateTime.now().toIso8601String().substring(0, 10),
          'note': noteCtrl.text.isEmpty ? null : noteCtrl.text,
        });
      } else {
        await dio.put('/debt-notices/${existing['id']}', data: {
          'notice_type': noticeType,
          if (debtValue != existing['debt_amount']) 'debt_amount': debtValue,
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

  Future<void> _pickAccount(BuildContext ctx, void Function(int, String, double, String?) onPick) async {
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
  final void Function(int, String, double, String?) onPick;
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

const _accountPickerPageSize = 200;

class _AccountPickerDialogState extends State<_AccountPickerDialog> {
  List<Map<String, dynamic>>? _accounts;
  List<Map<String, dynamic>> _filtered = [];
  bool _isLoading = true;
  String? _error;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _filterTimer;
  int _request = 0;
  bool _searching = false;
  bool _more = false;
  bool _failed = false;
  void _firstPage(List<DirectoryRow> rows) {
    _accounts = rows;
    _filtered = rows;
    _more = rows.length >= _accountPickerPageSize;
    _isLoading = false;
  }

  @override
  void initState() {
    super.initState();
    if (widget.cachedAccounts != null) {
      _firstPage(widget.cachedAccounts!);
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
    _filterTimer?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    try {
      final resp = await widget.dio.get('/accounts/', queryParameters: {'limit': _accountPickerPageSize});
      if (resp.statusCode == 200 && mounted) {
        final accounts = (resp.data as List).cast<Map<String, dynamic>>();
        widget.onAccountsLoaded(accounts);
        setState(() => _firstPage(accounts));
        // Фокус на поиске
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _searchFocus.requestFocus();
        });
      }
    } catch (e) {
      if (mounted) setState(() { _error = '$e'; _isLoading = false; });
    }
  }

  void _onSearch(String input) {
    final accounts = _accounts;
    if (accounts == null) return;
    ++_request;
    _filterTimer?.cancel();
    final query = input.trim();
    if (query.isEmpty || accounts.length < _accountPickerPageSize) {
      final result = query.isEmpty ? accounts :
          AddressSearchQuery(query, identifierMinLength: 1).accounts(accounts);
      setState(() {
        _filtered = result;
        _more = query.isEmpty && accounts.length >= _accountPickerPageSize;
        _failed = _searching = false;
      });
      return;
    }
    setState(() {
      _filtered = [];
      _searching = true;
      _more = _failed = false;
    });
    _filterTimer = Timer(const Duration(milliseconds: 300), _nextPage);
  }

  Future<void> _nextPage() async {
    final request = ++_request;
    final query = _searchCtrl.text.trim();
    setState(() {
      _searching = true;
      _failed = false;
    });
    try {
      final response = await widget.dio.get('/accounts/', queryParameters: {
        if (query.isNotEmpty) 'search': query,
        'skip': _filtered.length, 'limit': _accountPickerPageSize,
      });
      if (!mounted || request != _request) return;
      final rows = (response.data as List).cast<DirectoryRow>();
      final seen = _filtered.map((row) => row['id']).toSet();
      final fresh = rows.where((row) => seen.add(row['id'])).toList();
      setState(() {
        _filtered = [..._filtered, ...fresh];
        _more = rows.length >= _accountPickerPageSize && fresh.isNotEmpty;
      });
    } catch (_) {
      if (mounted && request == _request) setState(() => _failed = true);
    } finally {
      if (mounted && request == _request) setState(() => _searching = false);
    }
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
                        (_accounts?.length ?? 0) >= _accountPickerPageSize
                            ? 'Загружено ЛС: ${_filtered.length}'
                            : '${_filtered.length} из ${_accounts?.length ?? 0}',
                        style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Expanded(child: ListView.builder(
                      itemCount: _filtered.length + (_more || _searching || _failed ? 1 : 0),
                      itemBuilder: (_, i) {
                        if (i == _filtered.length) {
                          return _searching ? const LinearProgressIndicator() :
                              TextButton(onPressed: _nextPage,
                                child: Text(_failed ? 'Повторить поиск' : 'Показать ещё ЛС'));
                        }
                        final a = _filtered[i];
                        return ListTile(
                          dense: true,
                          title: Text('${a['fio'] ?? ''} (ЛС: ${a['account_number'] ?? ''})', style: const TextStyle(fontSize: 13)),
                          subtitle: Text(a['address'] ?? '', style: const TextStyle(fontSize: 11)),
                          onTap: () async {
                            if (_isLoading) return;
                            setState(() => _isLoading = true);
                            double debt = 0;
                            String? period;
                            try {
                              final pdResp = await widget.dio.get('/payment-documents/', queryParameters: {
                                'account_id': a['id'],
                                'limit': 1,
                              });
                              if (pdResp.statusCode == 200) {
                                final docs = pdResp.data is List ? pdResp.data as List : (pdResp.data['items'] ?? []) as List;
                                if (docs.isNotEmpty) {
                                  final doc = docs.first as Map<String, dynamic>;
                                  period = doc['period_date'] as String?;
                                  debt = (doc['total_debt_end'] as num?)?.toDouble() ??
                                      _serviceLabels.keys.fold<double>(
                                        0,
                                        (sum, key) => sum + ((doc['debt_${key}_end'] as num?) ?? 0),
                                      );
                                }
                              }
                            } on DioException {
                              // При недоступности ПД сумму можно ввести вручную.
                            }
                            if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
                            widget.onPick(a['id'] as int, '${a['fio'] ?? ''} (ЛС: ${a['account_number'] ?? ''})', debt, period);
                            Navigator.pop(context);
                          },
                        );
                      },
                    )),
                  ]),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
//  ДИАЛОГ МАССОВОЙ ОТПРАВКИ ОБЪЯВЛЕНИЙ ЖИЛЬЦАМ
// ═══════════════════════════════════════════════════════════════════

class _MassSendAnnouncementsDialog extends StatefulWidget {
  final Dio dio;
  final List<Map<String, dynamic>> allNotices;
  final List<Map<String, dynamic>> draftNotices;
  final List<int>? preselectedIds;
  final List<Map<String, dynamic>> preselectedNotices;
  final String? filterType;
  final String? filterStatus;
  final String Function(List<Map<String, dynamic>>) defaultTitleFor;
  final String Function(Object) extractError;

  const _MassSendAnnouncementsDialog({
    required this.dio,
    required this.allNotices,
    required this.draftNotices,
    required this.preselectedIds,
    required this.preselectedNotices,
    required this.filterType,
    required this.filterStatus,
    required this.defaultTitleFor,
    required this.extractError,
  });

  @override
  State<_MassSendAnnouncementsDialog> createState() =>
      _MassSendAnnouncementsDialogState();
}

class _MassSendAnnouncementsDialogState
    extends State<_MassSendAnnouncementsDialog> {
  late String _scope;
  late TextEditingController _titleCtrl;
  final TextEditingController _customBodyCtrl = TextEditingController();
  bool _titleEditedManually = false;
  bool _usePersonalText = true;
  String _priority = 'urgent';
  int _durationHours = 168; // 7 дней
  bool _forceFullscreen = true;
  bool _showOnEveryLaunch = true;
  bool _markAsSent = true;
  late bool _skipAlreadySent;
  bool _skipActiveDuplicate = true;
  bool _sending = false;

  static const _durationOptions = <(int, String)>[
    (24, '24 ч'),
    (72, '3 дня'),
    (168, '7 дней'),
    (360, '15 дней'),
    (720, '30 дней'),
  ];

  bool get _isPreselected =>
      widget.preselectedIds != null && widget.preselectedIds!.isNotEmpty;

  List<Map<String, dynamic>> _resolveTargets(String sc) {
    if (sc == 'selected') return widget.preselectedNotices;
    if (sc == 'drafts') return widget.draftNotices;
    return widget.allNotices;
  }

  @override
  void initState() {
    super.initState();
    _scope = _isPreselected
        ? 'selected'
        : (widget.draftNotices.isNotEmpty ? 'drafts' : 'all');
    final initialTargets = _resolveTargets(_scope);
    _titleCtrl = TextEditingController(
      text: _isPreselected && initialTargets.length != widget.preselectedIds!.length
          ? ''
          : widget.defaultTitleFor(initialTargets),
    );
    _skipAlreadySent = initialTargets.isEmpty
        ? true
        : initialTargets
            .any((n) => n['status'] != 'sent' && n['status'] != 'delivered');
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _customBodyCtrl.dispose();
    super.dispose();
  }

  Future<void> _doSend(List<Map<String, dynamic>> targets) async {
    if (_sending) return;
    if (!_usePersonalText && _customBodyCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Введите текст объявления или включите персональный текст',
          ),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    setState(() => _sending = true);
    try {
      final payload = <String, dynamic>{
        'priority': _priority,
        'duration_hours': _durationHours,
        'force_fullscreen': _forceFullscreen,
        'show_on_every_launch': _showOnEveryLaunch,
        'mark_as_sent': _markAsSent,
        'skip_already_sent': _skipAlreadySent,
        'skip_active_duplicate': _skipActiveDuplicate,
        if (_titleCtrl.text.trim().isNotEmpty) 'title': _titleCtrl.text.trim(),
        if (!_usePersonalText && _customBodyCtrl.text.trim().isNotEmpty)
          'body_template': _customBodyCtrl.text.trim(),
      };
      if (_isPreselected) {
        payload['notice_ids'] = widget.preselectedIds;
      } else {
        final ids = targets
            .map((n) => n['id'])
            .whereType<num>()
            .map((x) => x.toInt())
            .toList();
        if (ids.isNotEmpty) {
          payload['notice_ids'] = ids;
        } else {
          if (widget.filterType != null) {
            payload['notice_type'] = widget.filterType;
          }
          if (_scope == 'drafts') {
            payload['status'] = 'draft';
          } else if (widget.filterStatus != null) {
            payload['status'] = widget.filterStatus;
          }
        }
      }
      final resp = await widget.dio.post(
        '/debt-notices/mass-send-announcements',
        data: payload,
      );
      if (!mounted) return;
      final data = resp.data is Map
          ? (resp.data as Map).cast<String, dynamic>()
          : <String, dynamic>{};
      Navigator.pop(context, data);
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('❌ ${widget.extractError(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final targets = _resolveTargets(_scope);
    final uniqueAccIds = targets
        .map((n) => n['account_id'])
        .whereType<num>()
        .map((x) => x.toInt())
        .toSet();
    final effectiveCount = _isPreselected ? widget.preselectedIds!.length : targets.length;
    final allLoaded = targets.length == effectiveCount;
    final unsentCount = targets
        .where((n) => n['status'] != 'sent' && n['status'] != 'delivered')
        .length;
    final sendableCount =
        _skipAlreadySent && allLoaded ? unsentCount : effectiveCount;
    final totalDebt = targets.fold<double>(
      0,
      (s, n) => s + ((n['debt_amount'] as num?)?.toDouble() ?? 0),
    );

    return AlertDialog(
      icon: IosSquircleIcon(
        icon: Icons.campaign_rounded,
        color: AppTheme.orange(context),
        size: 46,
      ),
      title: Text(
        _isPreselected && widget.preselectedIds!.length == 1
            ? 'Отправить объявление жильцу'
            : 'Массовая отправка жильцам',
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!_isPreselected) ...[
                SegmentedButton<String>(
                  segments: [
                    ButtonSegment(
                      value: 'drafts',
                      label: Text(
                        'Черновики (${widget.draftNotices.length})',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    ButtonSegment(
                      value: 'all',
                      label: Text(
                        'Все в списке (${widget.allNotices.length})',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                  selected: {_scope},
                  onSelectionChanged: _sending
                      ? null
                      : (s) => setState(() {
                            _scope = s.first;
                            final nextTargets = _resolveTargets(_scope);
                            if (!_titleEditedManually) {
                              _titleCtrl.text =
                                  widget.defaultTitleFor(nextTargets);
                            }
                            if (_scope == 'drafts') {
                              _skipAlreadySent = true;
                            }
                          }),
                ),
                const SizedBox(height: 10),
              ],
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.orange(context).withAlpha(22),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppTheme.orange(context).withAlpha(90),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Персональные объявления через систему «Объявления жильцам»',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.orange(context),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Уведомлений: $effectiveCount'
                      '${allLoaded && uniqueAccIds.isNotEmpty ? ' · Уникальных ЛС: ${uniqueAccIds.length}' : ''}'
                      '${allLoaded && totalDebt > 0 ? ' · Долг: ${totalDebt.toStringAsFixed(2)} ₽' : ''}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('mass_ann_title_field'),
                controller: _titleCtrl,
                enabled: !_sending,
                maxLength: 200,
                onChanged: (_) => _titleEditedManually = true,
                decoration: const InputDecoration(
                  labelText: 'Заголовок объявления у жильца',
                  hintText: 'Досудебное уведомление о задолженности',
                  helperText:
                      'Пусто — подберётся автоматически по типу уведомления',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Срочность объявления',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'info',
                    label: Text('Обычное', style: TextStyle(fontSize: 12)),
                  ),
                  ButtonSegment(
                    value: 'warning',
                    label: Text('Важное', style: TextStyle(fontSize: 12)),
                  ),
                  ButtonSegment(
                    value: 'urgent',
                    label: Text('Срочное', style: TextStyle(fontSize: 12)),
                  ),
                ],
                selected: {_priority},
                onSelectionChanged:
                    _sending ? null : (s) => setState(() => _priority = s.first),
              ),
              const SizedBox(height: 10),
              const Text(
                'Срок показа в приложении жильца',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (hrs, lbl) in _durationOptions)
                    ChoiceChip(
                      label: Text(lbl, style: const TextStyle(fontSize: 12)),
                      selected: _durationHours == hrs,
                      visualDensity: VisualDensity.compact,
                      onSelected: _sending
                          ? null
                          : (_) => setState(() => _durationHours = hrs),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Персональный текст каждого уведомления',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Каждый жилец увидит текст своего уведомления',
                  style: TextStyle(fontSize: 11),
                ),
                value: _usePersonalText,
                onChanged:
                    _sending ? null : (v) => setState(() => _usePersonalText = v),
              ),
              if (!_usePersonalText) ...[
                const SizedBox(height: 6),
                TextField(
                  key: const Key('mass_ann_custom_body_field'),
                  controller: _customBodyCtrl,
                  enabled: !_sending,
                  maxLines: 4,
                  maxLength: 5000,
                  decoration: const InputDecoration(
                    labelText: 'Шаблон текста объявления',
                    hintText:
                        'Уважаемый(ая) {fio}! По ЛС {account_number} ({address}) имеется задолженность {debt_amount} за {period}...',
                    helperText:
                        'Подстановки: {fio}, {account_number}, {address}, {debt_amount}, {period}',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const Divider(height: 12),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Поднимать на весь экран поверх приложения',
                  style: TextStyle(fontSize: 12.5),
                ),
                value: _forceFullscreen,
                onChanged:
                    _sending ? null : (v) => setState(() => _forceFullscreen = v),
              ),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Показывать при каждом входе пока действует срок',
                  style: TextStyle(fontSize: 12.5),
                ),
                value: _showOnEveryLaunch,
                onChanged: _sending
                    ? null
                    : (v) => setState(() => _showOnEveryLaunch = v),
              ),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Отметить уведомления как «Отправлено»',
                  style: TextStyle(fontSize: 12.5),
                ),
                subtitle: const Text(
                  'Для досудебных автоматически переведёт воронку на этап «Досудебная отправлена»',
                  style: TextStyle(fontSize: 11),
                ),
                value: _markAsSent,
                onChanged:
                    _sending ? null : (v) => setState(() => _markAsSent = v),
              ),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Пропускать уже отправленные уведомления',
                  style: TextStyle(fontSize: 12.5),
                ),
                value: _skipAlreadySent,
                onChanged: _sending
                    ? null
                    : (v) => setState(() => _skipAlreadySent = v),
              ),
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Не дублировать активное объявление по тому же ЛС',
                  style: TextStyle(fontSize: 12.5),
                ),
                value: _skipActiveDuplicate,
                onChanged: _sending
                    ? null
                    : (v) => setState(() => _skipActiveDuplicate = v),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          key: const Key('mass_ann_submit_btn'),
          onPressed:
              (_sending || sendableCount == 0) ? null : () => _doSend(targets),
          style: FilledButton.styleFrom(
            backgroundColor: AppTheme.orange(context),
          ),
          icon: _sending
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.campaign_rounded, size: 18),
          label: Text(
            _sending ? 'Отправка...' : 'Отправить ($sendableCount)',
          ),
        ),
      ],
    );
  }
}
