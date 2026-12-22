import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/cashier_detail_models.dart';
import '../services/base_api_service.dart';
import '../widgets/house_selection_dialog.dart';
import '../widgets/house_kind_filter.dart';
import '../services/location_service.dart';
import '../services/file_export_helper.dart';
import '../services/print_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/compact_house_address.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/money_format.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/print_preview_pane.dart';
import '../widgets/printer_selector_bar.dart';
import '../widgets/review_common_widgets.dart';
import '../utils/house_row_search.dart';
import '../models/location_models.dart';
import 'accountant_help_screen.dart';

/// Возвращает список информационных QR-кодов для конкретного Л/С в пакетном предпросмотре.
///
/// Если сервер уже положил персональные `info_qrs`/`info_qr_codes` внутрь `item`,
/// использует их (в них QR 1 уже содержит персональную ссылку `/jkh/?r={token}`).
/// Иначе подставляет персональный `jkh_portal_url` / `account_qr_invite_token`
/// поверх общего списка `batchFallback`.
List<Map<String, dynamic>> resolveBatchReceiptItemInfoQrs(
  Map<String, dynamic> item,
  List<Map<String, dynamic>> batchFallback,
) {
  final rawItemQrs = item['info_qrs'] ?? item['info_qr_codes'];
  if (rawItemQrs is List && rawItemQrs.isNotEmpty) {
    final parsed = rawItemQrs
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((e) => (e['url'] ?? '').toString().trim().isNotEmpty)
        .toList();
    if (parsed.isNotEmpty) return parsed;
  }

  final itemJkhUrl = (item['jkh_portal_url'] ?? '').toString().trim();
  final itemToken = (item['account_qr_invite_token'] ?? '').toString().trim();
  final personalJkhUrl = itemJkhUrl.contains('?r=')
      ? itemJkhUrl
      : (itemToken.isNotEmpty
          ? ReceiptDataModel.buildJkhPortalUrl(itemToken)
          : itemJkhUrl);

  if (batchFallback.isEmpty) {
    if (personalJkhUrl.isEmpty) return const [];
    return [
      {
        'key': 'jkh_portal',
        'title': 'Кабинет жильца',
        'label': 'Кабинет жильца',
        'url': personalJkhUrl,
      },
    ];
  }

  return batchFallback.map((qr) {
    final copy = Map<String, dynamic>.from(qr);
    if (copy['key'] == 'jkh_portal' && personalJkhUrl.isNotEmpty) {
      copy['url'] = personalJkhUrl;
    }
    return copy;
  }).toList();
}

/// Экран «Настройки → Биллинг и начисления → Квитанции».
///
/// - Адаптивный Split View (`>= 960px`: слева `410px` настройки, справа живой
///   предпросмотр листов А4 и расчёт расхода бумаги) / Mobile (`< 960px`);
/// - N-up раскладка **`1 / 2 / 4 / 6 / 8`** квитанций на 1 лист А4 с авто-ориентацией
///   (`2×4` Portrait для 8-up и `2×3` для 6-up с читаемым QR `25–26 мм`);
/// - Пунктирные линии отреза, фильтр «Только с долгом», выбор шаблона (передаётся в API!),
///   выбор принтера (`PrinterSelectorBar`), диапазон страниц (`page_from..page_to`);
/// - Мгновенный предпросмотр листов на базе `GET /api/v1/receipts/batch-data`.
class ReceiptGenerationScreen extends ConsumerStatefulWidget {
  const ReceiptGenerationScreen({super.key});

  @override
  ConsumerState<ReceiptGenerationScreen> createState() =>
      _ReceiptGenerationScreenState();
}

class _ReceiptGenerationScreenState
    extends ConsumerState<ReceiptGenerationScreen>
    with RealtimeScreenMixin<ReceiptGenerationScreen> {
  List<Map<String, dynamic>> _allLocations = [];
  Map<String, dynamic>? _selectedLocation;
  String? _selectedPeriod;
  List<String> _periods = [];
  Map<String, dynamic> _stats = {};
  bool _statsFailed = false;

  List<Map<String, dynamic>> _orgs = [];
  Map<String, dynamic>? _selectedOrg;
  // Эти четыре макета входят в приложение. Отсутствие ответа справочника
  // при прерванной загрузке не мешает выбрать их для локальной печати.
  List<Map<String, dynamic>> _templates = const [
    {'key': 'standard', 'label': 'Подробная'},
    {'key': 'compact', 'label': 'Компактная'},
    {'key': 'epd43', 'label': 'ЕПД'},
    {'key': 'bank', 'label': 'Банковская'},
  ];
  String _selectedTemplate = 'standard';

  String _generationType = 'by_house'; // by_house | by_account
  bool _onlyDebtors = false;
  int _perPage = 4; // 1 | 2 | 4 | 6 | 8
  String _orientation = 'auto'; // auto | portrait | landscape
  bool _cutLines = true;
  bool _customPageRange = false;

  final TextEditingController _accountIdCtrl = TextEditingController();
  final TextEditingController _pageFromCtrl = TextEditingController(text: '1');
  final TextEditingController _pageToCtrl = TextEditingController(text: '1');

  PrintPreferences _prefs = const PrintPreferences();
  Printer? _selectedPrinter;

  // Данные предпросмотра (`GET /receipts/batch-data`)
  bool _batchLoading = false;
  int _batchRequest = 0;
  int _statsRequest = 0;
  int _locationsRequest = 0;
  int _orgsRequest = 0;
  int _periodsRequest = 0;
  int _templatesRequest = 0;
  int _refreshRequest = 0;
  bool _refreshing = false;
  bool _previewRequested = false;
  String? _batchError;
  List<Map<String, dynamic>> _batchItems = const [];
  List<Map<String, dynamic>> _batchInfoQrs = const [];
  bool _qrReady = true;
  String? _qrError;
  int _previewPage = 1;

  bool _busy = false;
  String? _busyAction; // 'print' | 'download'

  @override
  void initState() {
    super.initState();
    _initScreen();
    subscribeRealtime(
      const {
        'payment_document',
        'cashier_operation',
        'org_requisites',
        'saved_location',
        'account',
        'tariff',
        'extra_service',
        'subsidy', 'benefit', 'receipt_reconcile', 'extra_service_subscriber',
        'account_extra_service', 'organization', 'receipt_template',
      },
      readsFromServer: true,
      onEvents: _refreshPreview,
    );
  }

  Future<void> _refreshPreview(List<RealtimeDomainEvent> events) async {
    final request = ++_refreshRequest;
    bool affects(String scope) => events.any((e) => e.matchesEntity(scope));
    final periods = events.any((e) => e.matchesEntity('payment_document') &&
        (e.isBulkReload || e.action != RealtimeAction.update ||
         e.entityData?.containsKey('period_date') == true));
    setState(() => _refreshing = true);
    await Future.wait([
      if (affects('org_requisites') || affects('organization')) _loadOrgs(),
      if (affects('receipt_template') || affects('org_requisites')) _loadTemplates(),
      if (affects('saved_location')) _loadLocations(),
      if (periods) _loadPeriods(refreshStats: false),
    ]);
    if (!mounted || request != _refreshRequest) return;
    setState(() => _refreshing = false);
    _loadStats();
    if (_previewRequested) _loadBatchPreview(silent: true);
  }

  @override
  void dispose() {
    _accountIdCtrl.dispose();
    _pageFromCtrl.dispose();
    _pageToCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPrintPrefs() async {
    final prefs = await ref.read(printServiceProvider).loadPreferences();
    if (mounted) {
      setState(() {
        _prefs = prefs;
        _perPage = prefs.batchPerPage;
        _orientation = prefs.batchOrientation;
        _cutLines = prefs.cutLines;
      });
    }
  }

  Future<void> _initScreen() async {
    await Future.wait([
      _loadPrintPrefs(),
      _loadLocations(),
      _loadPeriods(),
      _loadOrgs(),
      _loadTemplates(),
    ]);
  }

  Future<void> _savePrintPrefs() async {
    final next = _prefs.copyWith(
      batchPerPage: _perPage,
      batchOrientation: _orientation,
      cutLines: _cutLines,
    );
    _prefs = next;
    await ref.read(printServiceProvider).savePreferences(next);
  }

  Future<void> _loadTemplates() async {
    final request = ++_templatesRequest;
    try {
      final resp = await ref.read(dioProvider).get('/receipts/templates');
      if (request == _templatesRequest && mounted && resp.data is List) {
        final list = (resp.data as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        setState(() {
          if (list.isNotEmpty) _templates = list;
          if (list.isNotEmpty &&
              !list.any((t) => t['key'] == _selectedTemplate)) {
            _selectedTemplate = list.first['key']?.toString() ?? 'standard';
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _loadLocations() async {
    final request = ++_locationsRequest;
    try {
      final locs = await firstHouseMenuPage(ref.read(dioProvider));
      if (request != _locationsRequest || !mounted) return;
      final selectedId = _selectedLocation?['id'] as int?;
      if (locs.length >= houseMenuLimit && selectedId != null &&
          !locs.any((row) => row['id'] == selectedId)) {
        try {
          final house = await ref.read(locationServiceProvider).getSavedLocation(selectedId);
          if (house.isOffBalance != true) locs.add({'id': house.id, 'name': house.name});
        } on DioException catch (error) {
          if (!const {403, 404, 410}.contains(error.response?.statusCode)) rethrow;
        }
      }
      if (request != _locationsRequest || !mounted) return;
      for (final loc in locs) {
        loc['address'] ??= loc['name'] ?? 'Дом #${loc['id']}';
      }
      locs.sort((a, b) => (a['address'] as String).compareTo(b['address'] as String));
      setState(() {
        _allLocations = locs;
        final id = _selectedLocation?['id'];
        if (id != null) {
          _selectedLocation = locs.where((item) => item['id'] == id).firstOrNull;
          if (_selectedLocation == null && _generationType == 'by_house') {
            ++_batchRequest;
            _batchLoading = false;
            _batchItems = const [];
            _batchError = 'Дом больше недоступен. Выберите другой дом.';
          }
        }
      });
    } catch (_) {}
  }

  Future<void> _loadOrgs() async {
    final request = ++_orgsRequest;
    try {
      final resp = await ref.read(dioProvider).get('/org-requisites/');
      if (request != _orgsRequest || !mounted || resp.data is! List) return;
      final list = (resp.data as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      setState(() {
        _orgs = list;
        final id = _selectedOrg?['id'];
        _selectedOrg = list.where((o) => o['id'] == id).firstOrNull ??
            list.where((o) => o['is_default'] == 1 || o['is_default'] == true).firstOrNull ??
            list.firstOrNull;
      });
    } catch (_) {}
  }

  Future<void> _loadPeriods({bool refreshStats = true}) async {
    final request = ++_periodsRequest;
    try {
      final resp = await ref.read(dioProvider).get('/payment-documents/periods');
      if (request != _periodsRequest || !mounted || resp.data is! List) return;
      final list = (resp.data as List).map((e) => e.toString()).toList();
      setState(() {
        _periods = list;
        if (!list.contains(_selectedPeriod)) _selectedPeriod = list.firstOrNull;
      });
      if (refreshStats) await _loadStats();
    } catch (_) {}
  }

  String? _periodYmParam() {
    final p = _selectedPeriod;
    if (p == null || p.isEmpty) return null;
    // Backend принимает YYYY-MM (или YYYY-MM-DD -> берём первые 7 символов).
    return p.length >= 7 ? p.substring(0, 7) : p;
  }

  Future<void> _loadStats() async {
    final request = ++_statsRequest;
    // Дом и месяц могли смениться. Нельзя подписывать новым выбором
    // статистику предыдущего запроса даже на время ожидания.
    setState(() {
      _stats = {};
      _statsFailed = false;
    });
    try {
      final params = <String, dynamic>{};
      if (_selectedLocation != null) params['location_id'] = _selectedLocation!['id'];
      final ym = _periodYmParam();
      if (ym != null) params['period'] = ym;
      final resp = await ref
          .read(dioProvider)
          .get('/receipts/stats', queryParameters: params);
      if (request != _statsRequest || !mounted) return;
      final data = Map<String, dynamic>.from(resp.data as Map);
      setState(() => _stats = data);
    } catch (_) {
      if (request == _statsRequest && mounted) {
        setState(() => _statsFailed = true);
      }
    }
  }

  void _invalidatePreview() {
    ++_batchRequest;
    _batchLoading = false;
    _previewRequested = false;
    _batchItems = const [];
    _batchInfoQrs = const [];
    _batchError = null;
    _previewPage = 1;
  }

  Future<void> _loadBatchPreview({bool silent = false}) async {
    if (_generationType == 'by_house' && _selectedLocation == null) return;
    if (_generationType == 'by_account' && _accountIdCtrl.text.trim().isEmpty) {
      return;
    }
    final request = ++_batchRequest;

    setState(() {
      _previewRequested = true;
      _batchLoading = true;
      _batchError = null;
    });

    try {
      final params = <String, dynamic>{
        'per_page': _effectivePerPage,
        'template': _selectedTemplate,
        'only_debtors': _generationType == 'by_house' && _onlyDebtors,
        if (_periodYmParam() != null) 'period': _periodYmParam(),
        if (_selectedOrg != null) 'org_id': _selectedOrg!['id'],
        if (_generationType == 'by_house')
          'location_id': _selectedLocation!['id']
        else
          'account_id': _accountIdCtrl.text.trim(),
      };
      final resp = await ref
          .read(dioProvider)
          .get('/receipts/batch-data', queryParameters: params);
      if (!mounted || request != _batchRequest) return;
      final data = Map<String, dynamic>.from(resp.data as Map);
      final items = ((data['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final infoQrs = (((data['info_qrs'] ?? data['info_qr_codes']) as List?) ??
              const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => (e['url'] ?? '').toString().trim().isNotEmpty)
          .toList();
      final totalPages =
          items.isEmpty ? 1 : (items.length / _effectivePerPage).ceil();
      setState(() {
        _batchItems = items;
        _batchInfoQrs = infoQrs;
        _qrReady = data['qr_ready'] != false && data['qr_valid'] != false;
        _qrError = data['qr_error']?.toString();
        _previewPage = silent ? _previewPage.clamp(1, totalPages) : 1;
        if (_generationType == 'by_house' && items.isNotEmpty) {
          if (!_customPageRange) {
            _pageFromCtrl.text = '1';
            _pageToCtrl.text = '$totalPages';
          } else {
            // Keep a manually chosen range, even when changing templates.
            // Incomplete user input is validated before printing.
            final from = int.tryParse(_pageFromCtrl.text.trim());
            final to = int.tryParse(_pageToCtrl.text.trim());
            if (from != null && to != null && from > 0 && to >= from) {
              _pageFromCtrl.text = '${from.clamp(1, totalPages)}';
              _pageToCtrl.text = '${to.clamp(1, totalPages)}';
            }
          }
        }
        _batchLoading = false;
      });
    } catch (e) {
      if (!mounted || request != _batchRequest) return;
      setState(() {
        _batchError = ErrorMessageMapper.map(e);
        _batchItems = const [];
        _batchLoading = false;
      });
    }
  }

  /// Эффективное число квитанций на лист (как в backend: `compact` + 1 → 2 на лист).
  int get _effectivePerPage =>
      (_selectedTemplate == 'compact' && _perPage == 1) ? 2 : _perPage;

  int get _totalPages {
    if (_batchItems.isEmpty) return 0;
    return (_batchItems.length / _effectivePerPage).ceil();
  }

  (int cols, int rows, bool isLandscape) _gridSpec() {
    final orient = _orientation;
    return switch (_effectivePerPage) {
      1 => orient == 'landscape' ? (1, 1, true) : (1, 1, false),
      2 => orient == 'landscape' ? (2, 1, true) : (1, 2, false),
      4 => orient == 'landscape' ? (2, 2, true) : (2, 2, false),
      6 => orient == 'landscape' ? (3, 2, true) : (2, 3, false),
      8 => orient == 'landscape' ? (4, 2, true) : (2, 4, false),
      _ => (2, 2, false),
    };
  }

  Future<Uint8List?> _fetchPdfBytes() async {
    final dio = ref.read(dioProvider);
    final params = <String, dynamic>{
      'template': _selectedTemplate,
      'per_page': _effectivePerPage,
      'orientation': _orientation,
      'cut_lines': _cutLines,
      if (_periodYmParam() != null) 'period': _periodYmParam(),
      if (_selectedOrg != null) 'org_id': _selectedOrg!['id'],
    };

    if (_generationType == 'by_account') {
      final acc = _accountIdCtrl.text.trim();
      if (acc.isEmpty) {
        _showSnack('Укажите номер лицевого счёта', isError: true);
        return null;
      }
      final resp = await dio.get(
        '/receipts/by-account/${Uri.encodeComponent(acc)}',
        queryParameters: params,
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(minutes: 5),
        ),
      );
      return Uint8List.fromList((resp.data as List).cast<int>());
    }

    if (_selectedLocation == null) {
      _showSnack('Выберите дом для формирования квитанций', isError: true);
      return null;
    }

    params['only_debtors'] = _onlyDebtors;
    if (_customPageRange) {
      final pf = int.tryParse(_pageFromCtrl.text.trim());
      final pt = int.tryParse(_pageToCtrl.text.trim());
      if (pf == null ||
          pt == null ||
          pf < 1 ||
          pt < pf ||
          (_totalPages > 0 && pt > _totalPages)) {
        _showSnack(
          'Проверьте диапазон страниц (например: с 1 по 5)',
          isError: true,
        );
        return null;
      }
      params['page_from'] = pf;
      params['page_to'] = pt;
    }

    final resp = await dio.get(
      '/receipts/by-location/${_selectedLocation!['id']}',
      queryParameters: params,
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: const Duration(minutes: 5),
      ),
    );
    return Uint8List.fromList((resp.data as List).cast<int>());
  }

  Future<void> _handlePrintBatch() async {
    if (_busy || _refreshing || _batchLoading) return;
    setState(() {
      _busy = true;
      _busyAction = 'print';
    });
    try {
      final (_, _, isLandscape) = _gridSpec();
      final fileName = _buildFilename();
      final bytes = await _fetchPdfBytes();
      if (bytes == null || !mounted) return;
      final result = await ref
          .read(printServiceProvider)
          .printPdf(
            bytes: bytes,
            jobName: fileName.replaceAll('.pdf', ''),
            fallbackFileName: fileName,
            printer: _selectedPrinter,
            format: isLandscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
          );
      if (!mounted) return;
      _showSnack(
        result.message,
        isError: result.isFailed,
        isWarning: result.usedFallback || result.isCancelled,
      );
    } catch (e) {
      if (mounted) {
        _showSnack(
          ErrorMessageMapper.map(
            e,
            fallback:
                'Не удалось выполнить печать. Сохраните квитанции кнопкой «Скачать PDF».',
          ),
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyAction = null;
        });
      }
    }
  }

  Future<void> _handleDownloadPdf() async {
    if (_busy || _refreshing || _batchLoading) return;
    setState(() {
      _busy = true;
      _busyAction = 'download';
    });
    try {
      final fileName = _buildFilename();
      final bytes = await _fetchPdfBytes();
      if (bytes == null || !mounted) return;
      final saved = await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: fileName,
        mimeType: 'application/pdf',
        subject: 'Квитанции ЖКУ',
      );
      if (!mounted) return;
      _showSnack(saved != null ? 'Сохранено: $saved' : 'PDF квитанций сформирован');
    } catch (e) {
      if (mounted) _showSnack(ErrorMessageMapper.map(e), isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyAction = null;
        });
      }
    }
  }

  String _buildFilename() {
    final base = _generationType == 'by_account'
        ? 'receipt_${_accountIdCtrl.text.trim()}'
        : 'receipts_${_selectedLocation?['address'] ?? 'house'}_${_effectivePerPage}up';
    final safe = base.replaceAll(RegExp(r'[^\w\-. а-яА-ЯёЁ]'), '_');
    return '$safe.pdf';
  }

  void _showSnack(
    String msg, {
    bool isError = false,
    bool isWarning = false,
  }) {
    final bg = isError
        ? AppTheme.red(context)
        : (isWarning ? AppTheme.orange(context) : AppTheme.green(context));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: bg,
      ),
    );
  }

  void _showHouseSearch() async {
    if (_allLocations.length >= houseMenuLimit) {
      final picked = await pickActiveHouse(context);
      if (mounted && picked != null) {
        setState(() => _selectedLocation = picked);
        _loadStats();
        _loadBatchPreview();
      }
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _HousePickerSheet(
        locations: _allLocations,
        selectedId: _selectedLocation?['id'] as int?,
        onSelected: (loc) {
          setState(() => _selectedLocation = loc);
          _loadStats();
          _loadBatchPreview();
        },
      ),
    );
  }

  void _openMobilePreviewSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          return Container(
            height: MediaQuery.sizeOf(sheetCtx).height * 0.88,
            decoration: BoxDecoration(
              color: Theme.of(sheetCtx).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            ),
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Предпросмотр листов А4',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(sheetCtx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _buildRightPreviewPanel(
                    sheetCtx,
                    onPageChanged: (p) {
                      setState(() => _previewPage = p);
                      setSheetState(() {});
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final isSplit = constraints.maxWidth >= 960;
      final compactBar = constraints.maxWidth < 400;

      return Scaffold(
        appBar: AppBar(
          title: const Text('Квитанции'),
          titleSpacing: compactBar ? 4 : null,
          actions: [
            if (!isSplit && _batchItems.isNotEmpty)
              if (compactBar)
                IconButton(
                  key: const Key('receipts_mobile_preview_btn'),
                  tooltip: 'Предпросмотр листов А4 ($_totalPages)',
                  onPressed: _openMobilePreviewSheet,
                  icon: const Icon(Icons.preview_rounded),
                )
              else
                TextButton.icon(
                  key: const Key('receipts_mobile_preview_btn'),
                  onPressed: _openMobilePreviewSheet,
                  icon: const Icon(Icons.preview_rounded, size: 18),
                  label: Text('Листы ($_totalPages)'),
                ),
            const AccountantHelpButton(AccountantTopic.receipts),
            const SizedBox(width: 8),
          ],
        ),
        body: isSplit
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  key: const Key('receipts_split_view'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 410,
                      child: SingleChildScrollView(
                        child: _buildConfigForm(context, showActionButtons: true),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: _buildRightPreviewPanel(
                        context,
                        onPageChanged: (p) => setState(() => _previewPage = p),
                      ),
                    ),
                  ],
                ),
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildConfigForm(context, showActionButtons: false),
                    const SizedBox(height: 12),
                    if (_batchLoading)
                      const LinearProgressIndicator()
                    else if (_batchError != null)
                      _previewError(context)
                    else
                      _buildPaperSummaryCard(context),
                    if (_batchItems.isNotEmpty && !_batchLoading) ...[
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _openMobilePreviewSheet,
                        icon: const Icon(Icons.preview_rounded, size: 18),
                        label: Text('Предпросмотр листов А4 ($_totalPages)'),
                      ),
                    ],
                  ],
                ),
              ),
        bottomNavigationBar: !isSplit
            ? SafeArea(
                top: false,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    border: Border(top: BorderSide(color: AppTheme.glassBorder(context))),
                  ),
                  child: _actionButtonsRow(context),
                ),
              )
            : null,
      );
    });
  }

  Widget _buildConfigForm(BuildContext context, {required bool showActionButtons}) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_statsFailed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Не удалось обновить статистику'),
            trailing: TextButton(
              onPressed: _loadStats,
              child: const Text('Повторить'),
            ),
          ),
        if (_stats.isNotEmpty) ...[
          _buildStatsCard(context),
          const SizedBox(height: 12),
        ],

        // Источник: По дому / По ЛС
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IosSegmentedControl<String>(
                segments: const {
                  'by_house': 'По дому',
                  'by_account': 'По Л/С',
                },
                selected: _generationType,
                onChanged: (v) {
                  setState(() {
                    _generationType = v;
                    _invalidatePreview();
                  });
                  if (v == 'by_house' && _selectedLocation != null) {
                    _loadBatchPreview();
                  }
                },
              ),
              const SizedBox(height: 12),

              // Период
              if (_periods.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  key: ValueKey('receipts_period_$_selectedPeriod'),
                  initialValue: _selectedPeriod,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Период',
                    prefixIcon: Icon(Icons.calendar_month_rounded, size: 18),
                    isDense: true,
                  ),
                  items: [
                    for (final p in _periods)
                      DropdownMenuItem(value: p, child: Text(formatPeriodRu(p))),
                  ],
                  onChanged: (v) {
                    setState(() => _selectedPeriod = v);
                    _loadStats();
                    _loadBatchPreview();
                  },
                ),
                const SizedBox(height: 10),
              ],

              // Организация
              if (_orgs.isNotEmpty) ...[
                DropdownButtonFormField<int>(
                  key: ValueKey('receipts_org_${_selectedOrg?['id']}'),
                  initialValue: _selectedOrg?['id'] as int?,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  selectedItemBuilder: (_) => [
                    for (final o in _orgs)
                      if (o['id'] == _selectedOrg?['id'])
                        Text(o['org_name']?.toString() ?? 'Без имени')
                      else
                        const SizedBox.shrink(),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Организация (реквизиты QR)',
                    prefixIcon: Icon(Icons.business_rounded, size: 18),
                    isDense: true,
                  ),
                  items: [
                    for (final o in _orgs)
                      DropdownMenuItem<int>(
                        value: o['id'] as int,
                        child: Text(o['org_name']?.toString() ?? 'Без имени'),
                      ),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _selectedOrg = _orgs.firstWhere((o) => o['id'] == v);
                    });
                    _loadBatchPreview();
                  },
                ),
                const SizedBox(height: 10),
              ],

              // Дом или Л/С
              if (_generationType == 'by_house')
                InkWell(
                  key: const Key('receipts_select_house_btn'),
                  onTap: _showHouseSearch,
                  borderRadius: BorderRadius.circular(12),
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Дом',
                      prefixIcon: Icon(Icons.apartment_rounded, size: 18),
                      suffixIcon: Icon(Icons.search_rounded, size: 18),
                      isDense: true,
                    ),
                    child: Text(
                      _selectedLocation != null
                          ? '${_selectedLocation!['address']}'
                          : 'Выберите дом (${_allLocations.length})',
                      style: TextStyle(
                        color: _selectedLocation != null
                            ? cs.onSurface
                            : cs.onSurface.withAlpha(130),
                      ),
                    ),
                  ),
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('receipts_account_field'),
                        controller: _accountIdCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Номер лицевого счёта',
                          prefixIcon: Icon(Icons.credit_card_rounded, size: 18),
                          isDense: true,
                        ),
                        onChanged: (_) => setState(_invalidatePreview),
                        onSubmitted: (_) => _loadBatchPreview(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed:
                          _batchLoading || _accountIdCtrl.text.trim().isEmpty
                          ? null
                          : _loadBatchPreview,
                      child: const Text('Показать'),
                    ),
                  ],
                ),

              const SizedBox(height: 10),

              // Шаблон квитанции (передаётся в API!)
              if (_templates.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  key: ValueKey('receipts_tpl_$_selectedTemplate'),
                  initialValue: _selectedTemplate,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: const InputDecoration(
                    labelText: 'Шаблон квитанции',
                    prefixIcon: Icon(Icons.description_outlined, size: 18),
                    isDense: true,
                  ),
                  items: [
                    for (final t in _templates)
                      DropdownMenuItem<String>(
                        value: t['key']?.toString() ?? 'standard',
                        child: Text(
                          (t['description'] ?? '').toString().isNotEmpty
                              ? '${t['label'] ?? t['key']} — ${t['description']}'
                              : '${t['label'] ?? t['key']}',
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      _selectedTemplate = v;
                      _previewPage = 1;
                    });
                    if (_previewRequested) _loadBatchPreview();
                  },
                ),
                const SizedBox(height: 6),
              ],

              if (_generationType == 'by_house')
                SwitchListTile.adaptive(
                  key: const Key('receipts_only_debtors_switch'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Только с задолженностью (> 0 ₽)', style: TextStyle(fontSize: 13)),
                  value: _onlyDebtors,
                  onChanged: (v) {
                    setState(() => _onlyDebtors = v);
                    _loadBatchPreview();
                  },
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // ── Раскладка N-up 1 / 2 / 4 / 6 / 8 на лист А4 ──
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.grid_view_rounded, size: 18, color: accent),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Квитанций на 1 лист А4 (N-up)',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final n in const [1, 2, 4, 6, 8])
                    ChoiceChip(
                      key: Key('receipts_nup_$n'),
                      selected: _effectivePerPage == n,
                      label: Text(
                        '$n на лист',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onSelected: _selectedTemplate == 'compact' && n == 1
                          ? null
                          : (_) {
                              setState(() {
                                _perPage = n;
                                _previewPage = 1;
                              });
                              _savePrintPrefs();
                              if (_previewRequested) _loadBatchPreview();
                            },
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'auto', label: Text('Авто', style: TextStyle(fontSize: 11.5))),
                  ButtonSegment(value: 'portrait', label: Text('Книжная', style: TextStyle(fontSize: 11.5))),
                  ButtonSegment(value: 'landscape', label: Text('Альбомная', style: TextStyle(fontSize: 11.5))),
                ],
                selected: {_orientation},
                onSelectionChanged: (s) {
                  setState(() => _orientation = s.first);
                  _savePrintPrefs();
                },
              ),
              SwitchListTile.adaptive(
                key: const Key('receipts_cut_lines_switch'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Пунктирные линии отреза', style: TextStyle(fontSize: 13)),
                value: _cutLines,
                onChanged: (v) {
                  setState(() => _cutLines = v);
                  _savePrintPrefs();
                },
              ),

              if (_generationType == 'by_house') ...[
                const Divider(height: 12),
                SwitchListTile.adaptive(
                  key: const Key('receipts_page_range_switch'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Печатать диапазон листов', style: TextStyle(fontSize: 13)),
                  subtitle: Text(
                    _customPageRange
                        ? 'QR и PDF соберутся только для указанных страниц'
                        : 'Печать всех листов пачки',
                    style: const TextStyle(fontSize: 11),
                  ),
                  value: _customPageRange,
                  onChanged: (v) => setState(() => _customPageRange = v),
                ),
                if (_customPageRange)
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('receipts_page_from_field'),
                          controller: _pageFromCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'С листа',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          key: const Key('receipts_page_to_field'),
                          controller: _pageToCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'По лист',
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // ── Выбор принтера ──
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PrinterSelectorBar(
                selectedPrinterUrl: _prefs.defaultPrinterUrl,
                onPrinterSelected: (p) {
                  _selectedPrinter = p;
                  final next = p == null
                      ? _prefs.copyWith(clearPrinter: true)
                      : _prefs.copyWith(defaultPrinterUrl: p.url, defaultPrinterName: p.name);
                  _prefs = next;
                  ref.read(printServiceProvider).savePreferences(next);
                },
              ),
              if (showActionButtons) ...[
                const SizedBox(height: 12),
                _actionButtonsRow(context),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _actionButtonsRow(BuildContext context) {
    final green = AppTheme.green(context);
    final blocked =
        _busy ||
        _refreshing ||
        _batchLoading ||
        (_generationType == 'by_account' && _batchItems.isEmpty);
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            key: const Key('receipts_print_btn'),
            onPressed: blocked ? null : _handlePrintBatch,
            style: FilledButton.styleFrom(
              backgroundColor: green,
              padding: const EdgeInsets.symmetric(vertical: 13),
            ),
            icon: _busy && _busyAction == 'print'
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.print_rounded, size: 18),
            label: const Text('Печать', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            key: const Key('receipts_download_pdf_btn'),
            onPressed: blocked ? null : _handleDownloadPdf,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 13),
            ),
            icon: _busy && _busyAction == 'download'
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.picture_as_pdf_rounded, size: 18),
            label: const Text('Скачать PDF', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
      ],
    );
  }

  Widget _buildPaperSummaryCard(BuildContext context) {
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final count = _batchItems.length;
    final sheets = _totalPages;
    final savedSheets = math.max(0, count - sheets);

    return IosGlassCard(
      key: const Key('receipts_paper_summary_card'),
      tintColor: count > 0 ? accent : null,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.eco_rounded, size: 18, color: green),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  count == 0
                      ? 'Выберите дом или Л/С для расчёта листов А4 и предпросмотра'
                      : '${pluralRu(count, 'квитанция', 'квитанции', 'квитанций')} → '
                        '${pluralRu(sheets, 'лист', 'листа', 'листов')} А4 при $_effectivePerPage на лист'
                        '${savedSheets > 0 ? ' · экономия ${pluralRu(savedSheets, 'лист', 'листа', 'листов')}' : ''}',
                  key: const Key('receipts_paper_summary_text'),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          if (count > 0 && _generationType == 'by_account')
            Text(
              'Л/С ${_accountIdCtrl.text.trim()} · ${_selectedPeriod == null ? 'Текущий период' : formatPeriodRu(_selectedPeriod)}',
            ),
          if (count > 0)
            ReviewStatusBadge(
              label: _qrReady ? 'QR готов (ГОСТ)' : (_qrError ?? 'Заполните реквизиты QR'),
              icon: _qrReady ? Icons.qr_code_2_rounded : Icons.warning_amber_rounded,
              color: _qrReady ? green : orange,
              compact: true,
            ),
        ],
      ),
    );
  }

  Widget _previewError(BuildContext context) => IosEmptyState(
    icon: Icons.error_outline_rounded,
    iconColor: AppTheme.red(context),
    title: 'Не удалось загрузить предпросмотр',
    subtitle: _batchError!,
    action: FilledButton.tonal(
      onPressed: _loadBatchPreview,
      child: const Text('Повторить'),
    ),
  );

  Widget _buildRightPreviewPanel(
    BuildContext context, {
    required ValueChanged<int> onPageChanged,
  }) {
    final (cols, rows, isLandscape) = _gridSpec();
    final aspect = isLandscape ? (297 / 210) : (210 / 297);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPaperSummaryCard(context),
        const SizedBox(height: 10),
        Expanded(
          child: _batchLoading
              ? const Center(child: CircularProgressIndicator())
              : _batchError != null
              ? SingleChildScrollView(child: _previewError(context))
              : _batchItems.isEmpty
              ? const IosEmptyState(
                  icon: Icons.receipt_long_rounded,
                  title: 'Нет квитанций для предпросмотра',
                  subtitle:
                      'Выберите дом или укажите Л/С слева, чтобы увидеть раскладку на листах А4.',
                )
              : PrintPreviewPane(
                  aspectRatio: aspect,
                  currentPage: _previewPage,
                  totalPages: _totalPages,
                  onPageChanged: onPageChanged,
                  sheetChild: _buildNupSheetWidget(cols, rows),
                ),
        ),
      ],
    );
  }

  Widget _buildNupSheetWidget(int cols, int rows) {
    final perSheet = _effectivePerPage;
    final start = (_previewPage - 1) * perSheet;
    final pageItems = _batchItems.skip(start).take(perSheet).toList();
    final compact = perSheet >= 4;
    final micro = perSheet >= 6;

    return Padding(
      padding: const EdgeInsets.all(6),
      child: Column(
        children: [
          for (var r = 0; r < rows; r++) ...[
            if (r > 0 && _cutLines) const DashedCutLine(axis: Axis.horizontal),
            Expanded(
              child: Row(
                children: [
                  for (var c = 0; c < cols; c++) ...[
                    if (c > 0 && _cutLines) const DashedCutLine(axis: Axis.vertical),
                    Expanded(
                      child: (r * cols + c < pageItems.length)
                          ? _batchReceiptCell(pageItems[r * cols + c], compact: compact, micro: micro)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _batchReceiptCell(
    Map<String, dynamic> item, {
    required bool compact,
    required bool micro,
  }) {
    final fs = micro ? 6.0 : (compact ? 7.2 : 9.0);
    final debt = (item['total_debt'] as num?)?.toDouble() ?? 0.0;
    final overpay = (item['overpayment'] as num?)?.toDouble() ?? 0.0;
    final pen = (item['penalties_total'] as num?)?.toDouble() ?? 0.0;
    final qrStr = item['qr_string']?.toString();
    final svcs = ((item['services'] as List?) ?? const []).whereType<Map>().toList();
    final itemInfoQrs = resolveBatchReceiptItemInfoQrs(item, _batchInfoQrs);

    return Container(
      margin: const EdgeInsets.all(2.5),
      padding: EdgeInsets.all(micro ? 3.5 : (compact ? 5 : 8)),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade400, width: 0.6),
        borderRadius: BorderRadius.circular(2.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: ClipRect(
                          child: SingleChildScrollView(
                            physics: const NeverScrollableScrollPhysics(),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${item['period_label'] ?? ''} · Л/С ${item['account_number'] ?? '—'}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: fs + 0.6, fontWeight: FontWeight.w800),
                                ),
                                Text(
                                  '${item['fio'] ?? '—'}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: fs, fontWeight: FontWeight.w600),
                                ),
                                Text(
                                  '${item['address'] ?? ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: fs - 0.5, color: Colors.black54),
                                ),
                                const SizedBox(height: 2),
                                if (_selectedTemplate == 'bank') ...[
                                  Text(
                                    'Получатель: ${_selectedOrg?['org_name'] ?? 'УК'}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: fs - 0.4, fontWeight: FontWeight.w700),
                                  ),
                                  Text(
                                    'ИНН ${_selectedOrg?['inn'] ?? '—'} · БИК ${_selectedOrg?['bik'] ?? '—'}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: fs - 0.7, color: Colors.black87),
                                  ),
                                  Text(
                                    'Подпись плательщика __________',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: fs - 0.8, color: Colors.black54),
                                  ),
                                ] else if (_selectedTemplate == 'epd43') ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                                    color: const Color(0xFFEEF4FB),
                                    child: Text(
                                      'ЕПД · Минстрой РФ № 43/пр',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: fs - 0.6,
                                        fontWeight: FontWeight.w700,
                                        color: const Color(0xFF1D4ED8),
                                      ),
                                    ),
                                  ),
                                ] else if (_selectedTemplate == 'compact' &&
                                    !svcs.any((s) => s['breakdown'] is Map)) ...[
                                  Text(
                                    'Сводка сальдо (без таблицы услуг)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: fs - 0.6, color: Colors.black54),
                                  ),
                                ],
                                for (final s in svcs)
                                  if (s['breakdown'] case final Map breakdown)
                                    Tooltip(
                                      message: [
                                        breakdown['formula'],
                                        breakdown['reading_summary'],
                                      ].whereType<String>().join('\n').trim(),
                                      child: Text(
                                        '${s['label']} · начислено ${breakdown['amount'].toString().replaceAll('.', ',')} ₽'
                                        ' · ${breakdown['summary']}'
                                        '${(breakdown['reading_summary'] ?? '').isEmpty ? '' : '\n${breakdown['reading_summary']}'}',
                                        maxLines: micro ? 2 : 4,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: fs - 0.6),
                                      ),
                                    )
                                  else if (_selectedTemplate == 'standard' || _selectedTemplate == 'epd43')
                                    Text(
                                      '${s['label']}: ${formatMoneyNumber((s['debt_end'] as num?) ?? 0)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: fs - 0.6),
                                    ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Text(
                        overpay >= 0.005
                            ? (() {
                                final ppd = item['payment_period_display'];
                                if (ppd is Map) {
                                  final hdr = (ppd['header'] ?? '').toString().trim();
                                  final ovt = (ppd['overpayment_text'] ?? '').toString().trim();
                                  if (hdr.isNotEmpty && ovt.isNotEmpty) return '$hdr · $ovt';
                                  if (hdr.isNotEmpty) return hdr;
                                  if (ovt.isNotEmpty) return ovt;
                                }
                                final adv = item['advance_breakdown'];
                                if (adv is Map && (adv['remainder_text'] ?? '').toString().isNotEmpty) {
                                  return adv['remainder_text'].toString();
                                }
                                if (adv is Map && (adv['months_label'] ?? '').toString().isNotEmpty) {
                                  return 'Переплата (${adv['months_label']}): ${formatRub(overpay)}';
                                }
                                return 'Переплата: ${formatRub(overpay)}';
                              })()
                            : (debt >= 0.005
                                ? 'К ОПЛАТЕ: ${formatRub(debt)}'
                                : 'ЗАДОЛЖЕННОСТИ НЕТ'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: fs + 0.8,
                          fontWeight: FontWeight.w800,
                          color: debt >= 0.005 ? Colors.red.shade800 : Colors.green.shade800,
                        ),
                      ),
                      if (pen >= 0.005)
                        Text(
                          'Пени: ${formatRub(pen)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: fs - 0.8, color: Colors.orange.shade900),
                        ),
                    ],
                  ),
                ),
                if (debt >= 0.005 && qrStr != null && qrStr.isNotEmpty) ...[
                  const SizedBox(width: 3),
                  QrImageView(
                    data: qrStr,
                    size: micro ? 28 : (compact ? 40 : 64),
                    padding: const EdgeInsets.all(1),
                    backgroundColor: Colors.white,
                  ),
                ],
              ],
            ),
          ),
          if (itemInfoQrs.isNotEmpty) ...[
            const SizedBox(height: 2),
            Container(
              padding: const EdgeInsets.only(top: 2),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: Colors.grey.shade300, width: 0.5),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final qr in itemInfoQrs.take(3))
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          QrImageView(
                            data: (qr['url'] ?? '').toString(),
                            size: micro ? 16 : (compact ? 24 : 40),
                            padding: const EdgeInsets.all(1),
                            backgroundColor: Colors.white,
                          ),
                          Text(
                            (qr['title'] ?? qr['label'] ?? '').toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: (fs - 1.8).clamp(4.2, 7.5),
                              fontWeight: FontWeight.w600,
                              color: Colors.black87,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStatsCard(BuildContext context) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final total = _stats['total_accounts'] ?? 0;
    final withDebt = _stats['with_debt'] ?? 0;
    final totalDebt = (_stats['total_debt'] as num?)?.toDouble() ?? 0;

    return IosGlassCard(
      tintColor: accent,
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final debt = _statCol(
            context,
            formatRub(totalDebt, trimZeroCents: true),
            'Общий долг',
            totalDebt > 0 ? red : AppTheme.green(context),
          );
          final narrow = constraints.maxWidth < 480;
          final counters = Row(
            children: [
              Expanded(child: _statCol(context, '$total', 'Всего Л/С', accent)),
              Container(
                width: 0.75,
                height: 34,
                color: AppTheme.glassBorder(context),
              ),
              Expanded(
                child: _statCol(context, '$withDebt', 'С долг.', orange),
              ),
              if (!narrow) ...[
                Container(
                  width: 0.75,
                  height: 34,
                  color: AppTheme.glassBorder(context),
                ),
                Expanded(flex: 2, child: debt),
              ],
            ],
          );
          return narrow
              ? Column(children: [counters, const Divider(height: 16), debt])
              : counters;
        },
      ),
    );
  }

  Widget _statCol(BuildContext context, String val, String label, Color color) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            val,
            style: TextStyle(
              color: color,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(color: cs.onSurface.withAlpha(140), fontSize: 11),
        ),
      ],
    );
  }
}

/// Отдельный StatefulWidget для поиска дома с корректным `dispose()` контроллера.
class _HousePickerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> locations;
  final int? selectedId;
  final ValueChanged<Map<String, dynamic>> onSelected;

  const _HousePickerSheet({
    required this.locations,
    this.selectedId,
    required this.onSelected,
  });

  @override
  State<_HousePickerSheet> createState() => _HousePickerSheetState();
}

class _HousePickerSheetState extends State<_HousePickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  late final _houses = HouseRowSearch(widget.locations);
  HouseBuildingKind? _kind;
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final cs = Theme.of(context).colorScheme;
    final filtered = _houses.search(_query, _kind);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Container(
      height: MediaQuery.sizeOf(context).height * (keyboard > 0 ? 1 : 0.76),
      padding: EdgeInsets.only(bottom: keyboard),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      child: Column(
        children: [
          if (keyboard == 0)
            IosSheetHeader(
              title: 'Выбор дома',
              subtitle: pluralRu(filtered.length, 'дом', 'дома', 'домов'),
              icon: Icons.apartment_rounded,
              iconColor: accent,
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: IosSearchBar(
              controller: _searchCtrl,
              hintText: 'Поиск дома…',
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
          HouseKindFilter(
            kinds: _houses.kinds,
            value: _kind,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            onChanged: (value) => setState(() => _kind = value),
          ),
          Expanded(
            child: filtered.isEmpty
                ? const SingleChildScrollView(
                    child: IosEmptyState(
                      icon: Icons.search_off_rounded,
                      title: 'Дома не найдены',
                    ),
                  )
                : ListView.separated(
                    key: ValueKey((_query.trim(), _kind)),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final loc = filtered[i];
                      final address = loc['address']?.toString() ?? '';
                      final registry = loc.containsKey('gis_house_kind') || loc['gis_unique_number'] != null
                          ? '\n${houseRegistryText(loc['gis_house_kind'], loc['gis_unique_number'])}'
                          : '';
                      final isSelected = widget.selectedId == loc['id'];
                      return IosGlassCard(
                        tintColor: isSelected ? accent : null,
                        onTap: () {
                          widget.onSelected(loc);
                          Navigator.pop(context);
                        },
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        child: Row(
                          children: [
                            IosSquircleIcon(
                              icon: Icons.apartment_rounded,
                              color: isSelected ? accent : AppTheme.systemIndigo,
                              size: 32,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                '${compactHouseAddress(address, query: _query).label}$registry',
                                semanticsLabel: '$address$registry',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                            if (isSelected)
                              Icon(Icons.check_circle_rounded, color: accent, size: 22),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
