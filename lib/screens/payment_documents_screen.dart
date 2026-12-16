import 'dart:async';
import 'dart:convert';
import 'package:universal_io/universal_io.dart';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import '../models/legal_case_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/offline_outbox_repository.dart';
import '../services/base_api_service.dart';
import '../services/snapshot_pagination.dart';
import '../services/file_export_helper.dart';
import '../services/offline_cache_interceptor.dart';
import '../services/outbox_sync_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/server_reachability_service.dart';
import '../services/user_cache_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/io_error_checks.dart';
import '../utils/money_format.dart' show formatRub;
import '../utils/network_errors.dart';
import '../utils/offline_write.dart';
import '../utils/platform_info.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/gis_appeals_actions.dart';
import '../widgets/gis_payment_docs_actions.dart';
import '../widgets/ios_ui.dart';
import '../widgets/legal_case_badge.dart';
import '../widgets/legal_case_sheet.dart';
import '../widgets/month_year_picker_dialog.dart';
import '../widgets/resilient_ui.dart';
import '../widgets/sync_center_sheet.dart';
import 'cashier_detail_screen.dart';
import 'cashier_help_screen.dart';
import 'off_balance_screen.dart';
import 'receipt_diagnostics_screen.dart';
import 'receipt_reconcile_screen.dart';

/// Очищает текстовое поле перед отправкой в query-параметры экспорта:
/// удаляет `\r` (`%0D`) и управляющие символы, которые ломают DOCX/URL.
String sanitizeExportField(String? value, {bool keepNewlines = false}) {
  if (value == null) return '';
  final noCr = value.replaceAll('\r\n', '\n').replaceAll('\r', '');
  final noCtrl = noCr.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]+'), '');
  if (keepNewlines) {
    return noCtrl.trim();
  }
  return noCtrl.replaceAll(RegExp(r'[\t\n]+'), ' ').trim();
}

/// Определяет реальное расширение файла по заголовкам ответа сервера.
///
/// При больших выгрузках (сотни/тысячи должников) досудебные и объединённый
/// судебный приказ автоматически отдаются потоковым `.zip`-архивом из PDF/DOCX
/// томов — клиент должен сохранить файл именно как `.zip`, а не `.pdf`/`.docx`.
String detectExportExtension({
  required String fallbackExt,
  String? contentType,
  String? contentDisposition,
}) {
  if (contentDisposition != null && contentDisposition.isNotEmpty) {
    final match = RegExp(
      r'''filename\*?=(?:UTF-8''|")?[^";\s]+\.([a-zA-Z0-9]{2,5})''',
      caseSensitive: false,
    ).firstMatch(contentDisposition);
    if (match != null) {
      final fromName = match.group(1)!.toLowerCase();
      if (const {'zip', 'pdf', 'docx', 'xlsx', 'xml', 'json'}.contains(fromName)) {
        return fromName;
      }
    }
  }
  final ct = (contentType ?? '').toLowerCase();
  if (ct.contains('application/zip')) return 'zip';
  if (ct.contains('application/pdf')) return 'pdf';
  if (ct.contains('wordprocessingml')) return 'docx';
  if (ct.contains('spreadsheetml')) return 'xlsx';
  if (ct.contains('application/xml') || ct.contains('text/xml')) return 'xml';
  if (ct.contains('application/json')) return 'json';
  return fallbackExt;
}

/// Форматирует объём скачанных байт для индикатора потоковой загрузки.
String formatDownloadProgress(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} КБ';
  }
  final mb = bytes / (1024 * 1024);
  return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} МБ';
}

/// MIME-тип для экспортируемого файла (мобильный Share Sheet).
String exportMimeTypeForExt(String ext) {
  switch (ext) {
    case 'pdf':
      return 'application/pdf';
    case 'xml':
      return 'application/xml';
    case 'json':
      return 'application/json';
    case 'zip':
      return 'application/zip';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    default:
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  }
}

/// Человекочитаемое сообщение об ошибке экспорта без дампа длинного URL.
String formatPaymentExportError(Object error) {
  if (error is! DioException) {
    if (isHttpException(error)) {
      return 'Соединение с сервером прервано во время загрузки файла. '
          'Попробуйте выбрать конкретный дом или повторить попытку.';
    }
    if (isSocketException(error)) {
      return 'Нет связи с сервером. Проверьте подключение к интернету.';
    }
    return error.toString();
  }

  final data = error.response?.data;
  try {
    final decoded = data is List<int>
        ? jsonDecode(utf8.decode(data))
        : data is String
            ? jsonDecode(data)
            : data;
    if (decoded is Map && decoded['detail'] != null) {
      final detail = decoded['detail'];
      if (detail is String && detail.trim().isNotEmpty) return detail.trim();
      if (detail is List && detail.isNotEmpty) {
        final first = detail.first;
        if (first is Map && first['msg'] != null) {
          return first['msg'].toString();
        }
      }
      return detail.toString();
    }
  } catch (_) {
    // Не JSON — разберём по типу DioException/статусу ниже.
  }

  final status = error.response?.statusCode;
  if (status == 404) {
    return 'Нет должников по заданным фильтрам.';
  }
  if (status == 422) {
    return 'Некорректные параметры выгрузки. Проверьте даты и числовые поля.';
  }
  if (status == 502 || status == 503 || status == 504) {
    return 'Сервер не успел сформировать файл (HTTP $status). '
        'Выберите конкретный дом или сузьте фильтр и повторите.';
  }
  if (status != null && status >= 500) {
    return 'Внутренняя ошибка сервера (HTTP $status). Повторите попытку позже.';
  }

  switch (error.type) {
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.connectionTimeout:
      return 'Превышено время ожидания формирования файла. '
          'Выберите конкретный дом или задайте минимальный долг.';
    case DioExceptionType.connectionError:
      return 'Нет связи с сервером. Проверьте подключение к интернету.';
    case DioExceptionType.cancel:
      return 'Экспорт отменён.';
    case DioExceptionType.unknown:
    case DioExceptionType.badResponse:
    case DioExceptionType.badCertificate:
      final inner = error.error;
      if (isHttpException(inner)) {
        return 'Соединение с сервером прервано во время загрузки файла. '
            'Попробуйте выбрать конкретный дом или повторить попытку.';
      }
      if (isSocketException(inner)) {
        return 'Нет связи с сервером. Проверьте подключение к интернету.';
      }
      if (inner is TimeoutException) {
        return 'Превышено время ожидания ответа сервера.';
      }
      final msg = error.message;
      if (msg != null && msg.trim().isNotEmpty && !msg.contains('http')) {
        return msg.trim();
      }
      return 'Не удалось скачать файл. Проверьте соединение или сузьте фильтр.';
  }
}

/// Форматирует дату в русском формате `ДД.ММ.ГГГГ`.
String formatRuDate(DateTime dt) =>
    '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';

/// Парсит дату в формате `ДД.ММ.ГГГГ` (или ISO `YYYY-MM-DD`).
DateTime? parseRuDate(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final ruMatch = RegExp(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$').firstMatch(s);
  if (ruMatch != null) {
    final day = int.tryParse(ruMatch.group(1)!);
    final month = int.tryParse(ruMatch.group(2)!);
    final year = int.tryParse(ruMatch.group(3)!);
    if (day != null &&
        month != null &&
        year != null &&
        year >= 1 &&
        month >= 1 &&
        month <= 12 &&
        day >= 1 &&
        day <= 31) {
      final candidate = DateTime(year, month, day);
      if (candidate.year == year &&
          candidate.month == month &&
          candidate.day == day) {
        return candidate;
      }
    }
    return null;
  }
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return null;
  final iso = DateTime.tryParse(s);
  if (iso == null || iso.year < 1 || iso.toIso8601String().substring(0, 10) != s) {
    return null;
  }
  return iso;
}

/// Проверяет именно те параметры, которые будут отправлены на сервер.
String? validateLegalExportParams(
  Map<String, String> params, {
  String? selectedPeriodIso,
  bool hasCourtDecision = false,
}) {
  if (hasCourtDecision && params['exclude_court_decisions'] == 'true') {
    return 'Нельзя одновременно выбрать и исключить счета с судебным решением.';
  }
  if (params.containsKey('notice_date')) {
    final issued = parseRuDate(params['notice_date']!);
    final due = parseRuDate(params['deadline'] ?? '');
    if (issued == null || due == null) {
      return 'Введите дату уведомления и срок оплаты в формате дд.мм.гггг.';
    }
    if (due.isBefore(issued)) {
      return 'Срок оплаты не может быть раньше даты уведомления.';
    }
    return null;
  }
  final from = parseRuDate(params['period_from'] ?? '');
  final to = parseRuDate(params['period_to'] ?? '');
  if (from == null || to == null) return 'Проверьте даты периода задолженности.';
  if (from.isAfter(to)) return 'Начало периода позже его окончания.';
  final selected = DateTime.tryParse(selectedPeriodIso ?? '');
  if (selected != null &&
      (selected.isBefore(DateTime(from.year, from.month)) || selected.isAfter(to))) {
    return 'Выбранный месяц платёжного документа вне периода задолженности. '
        'Смените месяц в фильтрах или исправьте период.';
  }
  if ((params['contract_date'] ?? '').isNotEmpty &&
      parseRuDate(params['contract_date']!) == null) {
    return 'Проверьте дату договора.';
  }
  final tariff = double.tryParse(params['tariff_per_sqm'] ?? '0');
  if (tariff == null || !tariff.isFinite || tariff < 0) {
    return 'Укажите неотрицательный тариф или оставьте поле пустым.';
  }
  if (params['penalty_rate_mode'] == 'UD' &&
      parseRuDate(params['penalty_rate_date'] ?? '') == null) {
    return 'Укажите дату ставки.';
  }
  final start = parseRuDate(params['penalty_start'] ?? params['period_from']!);
  if (start == null || start.isAfter(to)) {
    return 'Проверьте дату начала просрочки. Она не может быть позже конца периода.';
  }
  if (params.containsKey('partial_payment_amount') ||
      params.containsKey('partial_payment_date')) {
    final day = parseRuDate(params['partial_payment_date'] ?? '');
    final amount = double.tryParse(params['partial_payment_amount'] ?? '');
    if (day == null || amount == null || !amount.isFinite || amount < 0.01) {
      return 'Для частичной оплаты укажите дату и сумму от одной копейки.';
    }
    if (day.isBefore(start) || day.isAfter(to)) {
      return 'Дата частичной оплаты вне периода расчёта.';
    }
  }
  return null;
}

/// Вычисляет срок оплаты по умолчанию для досудебного уведомления (`noticeDate + 15 дней`).
String computeDefaultDosudebDeadline(
  String noticeDateRu, {
  int days = 15,
  DateTime? fallbackNow,
}) {
  final base = parseRuDate(noticeDateRu) ?? (fallbackNow ?? DateTime.now());
  return formatRuDate(base.add(Duration(days: days)));
}

/// Формирует текстовый блок банковских реквизитов организации (включая КПП и ОГРН).
String buildOrgRequisitesExportText(Map<String, dynamic> r) {
  final parts = <String>[];
  final inn = sanitizeExportField(r['inn']?.toString());
  final kpp = sanitizeExportField(r['kpp']?.toString());
  final ogrn = sanitizeExportField(r['ogrn']?.toString());
  final bik = sanitizeExportField(r['bik']?.toString());
  final acc = sanitizeExportField(r['account_number']?.toString());
  final bank = sanitizeExportField(r['bank_name']?.toString());
  final corr = sanitizeExportField(r['corr_account']?.toString());
  if (inn.isNotEmpty) parts.add('ИНН: $inn');
  if (kpp.isNotEmpty) parts.add('КПП: $kpp');
  if (ogrn.isNotEmpty) parts.add('ОГРН: $ogrn');
  if (bik.isNotEmpty) parts.add('БИК: $bik');
  if (acc.isNotEmpty) parts.add('Р/с: $acc');
  if (bank.isNotEmpty) parts.add('Банк: $bank');
  if (corr.isNotEmpty) parts.add('Корр/с: $corr');
  return parts.join('\n');
}

/// Вычисляет динамический период задолженности (`periodFrom`, `periodTo`) для судебного приказа
/// без каких-либо жёстко зашитых дат.
({String periodFrom, String periodTo}) computeDefaultCourtOrderPeriod({
  String? selectedPeriodIso,
  List<String> availablePeriodsIso = const [],
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  final thisMonth = DateTime(current.year, current.month);
  final parsedPeriods = <DateTime>[];
  for (final raw in availablePeriodsIso) {
    final dt = DateTime.tryParse(raw.trim());
    if (dt != null && !DateTime(dt.year, dt.month).isAfter(thisMonth)) {
      parsedPeriods.add(DateTime(dt.year, dt.month, 1));
    }
  }
  parsedPeriods.sort();

  final selectedDt = selectedPeriodIso != null
      ? DateTime.tryParse(selectedPeriodIso.trim())
      : null;
  final endMonth = selectedDt != null
      ? DateTime(selectedDt.year, selectedDt.month, 1)
      : (parsedPeriods.isNotEmpty
          ? parsedPeriods.last
          : DateTime(current.year, current.month, 1));
  // Для последнего ПД учитываем платежи вплоть до дня расчёта, даже
  // если следующий месяц ещё не выставлен. Исторический срез заканчиваем
  // в выбранном месяце. Для одного ЛС список периодов уже отфильтрован.
  final latest = selectedDt == null ||
      (parsedPeriods.isNotEmpty && endMonth == parsedPeriods.last);
  final periodToDate = !endMonth.isBefore(thisMonth) || latest
      ? current
      : DateTime(endMonth.year, endMonth.month + 1, 0);

  final startMonth = parsedPeriods.isNotEmpty
      ? parsedPeriods.first
      : DateTime(periodToDate.year - 1, periodToDate.month, 1);
  final clampedStart =
      startMonth.isAfter(periodToDate) ? periodToDate : startMonth;

  return (
    periodFrom: formatRuDate(DateTime(clampedStart.year, clampedStart.month, 1)),
    periodTo: formatRuDate(periodToDate),
  );
}

/// Собирает query-параметры для GET `/payment-documents/` и `/statistics`.
///
/// Вынесено в чистую функцию для unit-тестов: при поиске (напр. `150а`)
/// выбранная сортировка сохраняется, а для формата `дом,кв` (`25,10`,
/// `150а,10`) принудительно сортируется по квартире по возрастанию.
/// Направление сортировки по умолчанию для выбранного поля в списке ПД.
///
/// Для сумм, дат и последних оплат — `desc` (самые свежие/крупные сверху),
/// для адреса, ФИО и номера Л/С — `asc` (А→Я, от меньшей квартиры к большей).
String defaultPaymentDocumentsSortOrder(String sortBy) {
  switch (sortBy) {
    case 'address':
    case 'apartment':
    case 'fio':
    case 'account_number':
      return 'asc';
    default:
      return 'desc';
  }
}

/// Форматирует ISO-дату последней оплаты (`YYYY-MM-DD...`) в `dd.MM.yyyy`.
String? formatLastPaymentDateRu(String? raw) {
  final s = raw?.trim() ?? '';
  if (s.length < 10) return null;
  final datePart = s.substring(0, 10);
  final parts = datePart.split('-');
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null || m < 1 || m > 12 || d < 1 || d > 31) {
    return null;
  }
  return '${d.toString().padLeft(2, '0')}.${m.toString().padLeft(2, '0')}.${y.toString().padLeft(4, '0')}';
}

Map<String, dynamic> buildPaymentDocumentsQueryParams({
  int? accountId,
  String? periodDate,
  int? locationId,
  String search = '',
  required String sortBy,
  required String sortOrder,
  bool hasDebt = false,
  bool hasOverpayment = false,
  bool hasCourtDecision = false,
  double? minDebt,
  double? maxDebt,
}) {
  final params = <String, dynamic>{};
  if (accountId != null) params['account_id'] = accountId;
  if (periodDate != null) params['period_date'] = periodDate;
  if (locationId != null) params['location_id'] = locationId;
  params['sort_by'] = sortBy;
  params['sort_order'] = sortOrder;
  final searchText = search.trim();
  if (searchText.isNotEmpty) {
    params['search'] = searchText;
    // При поиске дом,кв (включая литеру, напр. «150а,10») — сортировать по квартире
    if (RegExp(r'^\d+[а-яёА-ЯЁa-zA-Z]?\s*[,.]\s*\d+[а-яёА-ЯЁa-zA-Z]?$')
        .hasMatch(searchText)) {
      params['sort_by'] = 'apartment';
      params['sort_order'] = 'asc';
    }
  }
  if (hasDebt) params['has_debt'] = true;
  if (hasOverpayment) params['has_overpayment'] = true;
  if (hasCourtDecision) params['has_court_decision'] = true;
  if (minDebt != null) params['min_debt'] = minDebt;
  if (maxDebt != null) params['max_debt'] = maxDebt;
  return params;
}

/// Экран платежных документов с поиском, фильтрами, сортировкой и экспортом
class PaymentDocumentsScreen extends ConsumerStatefulWidget {
  final int? accountId;
  final String? accountNumber;
  final String? fio;
  final bool openCourtOrder;

  const PaymentDocumentsScreen({
    super.key,
    this.accountId,
    this.accountNumber,
    this.fio,
    this.openCourtOrder = false,
  });

  @override
  ConsumerState<PaymentDocumentsScreen> createState() => _PaymentDocumentsScreenState();
}

class _PaymentDocumentsScreenState extends ConsumerState<PaymentDocumentsScreen>
    with RealtimeScreenMixin<PaymentDocumentsScreen> {
  // Пагинация (умная подгрузка при скролле без жёсткого потолка в 200 строк)
  static const int _pageSize = 100;
  static const double _prefetchThresholdPx = 700.0;
  static const int _maxPreserveReloadLimit = 2000;

  // Данные
  List<Map<String, dynamic>> _documents = [];
  final Set<int> _loadedDocIds = <int>{};
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  String? _loadMoreError;
  int _nextSkip = 0;
  int _consecutiveEmptyAppends = 0;
  bool _showScrollToTop = false;
  String? _error;
  bool _isNetworkError = false;
  bool _servedFromCache = false;
  DateTime? _cachedAt;
  int _totalCount = 0;
  int _loadRequestId = 0;
  bool _windowLoading = false;
  int _statisticsRequest = 0;
  int _periodsRequest = 0;
  int _locationsRequest = 0;

  // Поиск и фильтры
  final _searchController = TextEditingController();
  final _listScrollController = ScrollController();
  String? _selectedPeriod;
  int? _selectedLocationId;
  String? _selectedLocationName;
  List<String> _periods = [];
  List<Map<String, dynamic>> _locations = [];

  // Фильтры долгов
  bool _hasDebt = false;
  bool _hasOverpayment = false;
  bool _hasCourtDecision = false;
  double? _minDebt;
  double? _maxDebt;

  // Сортировка
  String _sortBy = 'address';
  String _sortOrder = 'asc';

  // Статистика
  Map<String, dynamic> _stats = {};

  // Экспорт
  bool _isExporting = false;
  int _exportReceivedBytes = 0;
  bool _isGisExporting = false;

  DateTime? _parsePeriodDate(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    return DateTime(parsed.year, parsed.month, 1);
  }

  List<DateTime> get _availablePeriodDates => [
        for (final raw in _periods)
          if (_parsePeriodDate(raw) != null) _parsePeriodDate(raw)!,
      ];

  Future<void> _importPaymentDocsXls() async {
    await pickAndOpenPaymentDocsXlsImport(
      context,
      initialPeriod: _parsePeriodDate(_selectedPeriod),
      onCompleted: () {
        if (!mounted) return;
        _loadPeriods();
        _loadLocations();
        _loadDocuments();
      },
    );
  }

  Future<void> _exportGisPaymentDocs() async {
    if (_isGisExporting) return;
    final filters = _buildQueryParams()
      ..remove('account_id')
      ..remove('period_date')
      ..remove('sort_by')
      ..remove('sort_order');
    final selection = [
      if (widget.accountId != null) 'ЛС ${widget.accountNumber ?? widget.accountId}',
      ?_selectedLocationName,
      if (widget.accountId == null && _selectedLocationName == null)
        'Все дома с котельной на балансе',
      if (filters.containsKey('search')) 'Поиск «${filters['search']}»',
      if (_hasDebt) 'Должники',
      if (_hasOverpayment) 'С переплатой',
      if (_hasCourtDecision) 'С судебным решением',
      if (_minDebt != null) 'Долг от $_minDebt ₽',
      if (_maxDebt != null) 'Долг до $_maxDebt ₽',
    ].join(' · ');
    final options = await pickGisPaymentDocsExportOptions(
      context,
      initialPeriod: _parsePeriodDate(_selectedPeriod),
      availablePeriods: _availablePeriodDates,
    );
    if (options == null || !mounted) return;
    setState(() => _isGisExporting = true);
    try {
      await runGisPaymentDocsExport(
        context,
        ref,
        preselectedOptions: options,
        pdFilters: filters,
        selection: selection,
        accountIds: widget.accountId != null ? [widget.accountId!] : null,
      );
    } finally {
      if (mounted) setState(() => _isGisExporting = false);
    }
  }

  // Debounce таймеры
  Timer? _searchDebounce;
  ProviderSubscription<ServerReachability>? _reachabilitySub;
  ProviderSubscription<AsyncValue<OutboxSyncActivity>>? _outboxSyncSub;
  bool _wasOffline = false;

  bool _matchesDocFilters(Map<String, dynamic> doc) {
    if (widget.accountId != null && doc['account_id'] != widget.accountId) {
      return false;
    }
    if (_selectedPeriod != null &&
        doc['period_date']?.toString() != _selectedPeriod) {
      return false;
    }
    if (_selectedLocationId != null &&
        doc['location_id'] != _selectedLocationId) {
      return false;
    }
    final rawDebt =
        doc['total_debt_end'] ?? doc['debt_end'] ?? doc['total_debt'];
    final debtEnd = rawDebt is num
        ? rawDebt.toDouble()
        : double.tryParse(rawDebt?.toString() ?? '') ?? 0.0;
    if (_hasDebt && debtEnd <= 0.005) return false;
    if (_hasOverpayment && debtEnd >= -0.005) return false;
    if (_hasCourtDecision) {
      final lc = LegalCaseSummary.tryFromDynamic(doc['legal_case']);
      final isActiveDecision =
          (lc?.isActiveCourtDecision ?? false) ||
          (lc == null && doc['has_court_decision'] == true);
      if (!isActiveDecision) return false;
    }
    if (_minDebt != null && debtEnd < _minDebt!) return false;
    if (_maxDebt != null && debtEnd > _maxDebt!) return false;
    final q = _searchController.text.trim().toLowerCase();
    if (q.isNotEmpty) {
      final hay =
          '${doc['account_number'] ?? ''} ${doc['fio'] ?? ''} ${doc['address'] ?? ''} ${doc['location_name'] ?? ''}'
              .toLowerCase();
      if (!hay.contains(q)) return false;
    }
    return true;
  }

  int? _extractLegalEventAccountId(RealtimeDomainEvent event) {
    final ed = event.entityData;
    final rawFromData = ed?['account_id'];
    if (rawFromData is num) return rawFromData.toInt();
    if (rawFromData is String) {
      final parsed = int.tryParse(rawFromData);
      if (parsed != null) return parsed;
    }
    if (event.parentType == 'account' && event.parentId != null) {
      return event.parentId;
    }
    final rawId = event.entityId;
    return rawId == null ? null : int.tryParse(rawId);
  }

  /// Применяет патч `legal_case` к загруженным карточкам ПД по `account_id` in-place.
  void _applyLegalCasePatchToDocs(
    int accountId,
    Map<String, dynamic> summaryJson,
  ) {
    if (!mounted) return;
    final summary = LegalCaseSummary.fromJson(summaryJson);
    final normalized = summary.toJson();
    final isActiveDecision = summary.isActiveCourtDecision;

    final next = <Map<String, dynamic>>[];
    var changed = false;
    for (final doc in _documents) {
      final docAccId = (doc['account_id'] as num?)?.toInt();
      if (docAccId == accountId) {
        changed = true;
        final updated = Map<String, dynamic>.from(doc)
          ..['legal_case'] = normalized
          ..['has_court_decision'] = isActiveDecision;
        if (!_hasCourtDecision || isActiveDecision) {
          next.add(updated);
        }
      } else {
        next.add(doc);
      }
    }

    if (!changed) return;
    final delta = next.length - _documents.length;
    setState(() {
      _documents = next;
      _syncLoadedDocIds();
      _totalCount = (_totalCount + delta).clamp(0, 1 << 30);
      _nextSkip = (_nextSkip + delta).clamp(0, _totalCount);
    });
  }

  Future<void> _openLegalCaseSheetForDoc(Map<String, dynamic> doc) async {
    final accId = (doc['account_id'] as num?)?.toInt();
    if (accId == null) return;
    final updated = await showLegalCaseSheet(
      context,
      accountId: accId,
      accountNumber: doc['account_number']?.toString(),
      fio: doc['fio']?.toString(),
      address: (doc['address'] ?? doc['location_name'])?.toString(),
      initialSummary: LegalCaseSummary.tryFromDynamic(doc['legal_case']),
    );
    if (!mounted || updated == null) return;
    _applyLegalCasePatchToDocs(accId, updated.summary.toJson());
  }

  bool _tryPatchDocumentsInPlace(List<RealtimeDomainEvent> events) {
    if (_windowLoading || _isLoadingMore || events.isEmpty ||
        events.any((e) => e.isBulkReload)) {
      return false;
    }
    final hasOtherTypes = events.any((e) =>
        e.entityType != 'payment_document' &&
        e.entityType != 'cashier_operation' &&
        e.entityType != 'cashier_shift' &&
        e.entityType != 'legal_case');
    if (hasOtherTypes) return false;

    final pdEvents =
        events.where((e) => e.entityType == 'payment_document').toList();
    final legalEvents =
        events.where((e) => e.entityType == 'legal_case').toList();
    final hasCashierOps =
        events.any((e) => e.entityType == 'cashier_operation');

    // При сортировке «Последние оплаты» новая/отменённая оплата меняет порядок
    // строк и дату `last_payment_date` — делаем тихую перезагрузку списка.
    if (_sortBy == 'last_payment' && (pdEvents.isNotEmpty || hasCashierOps)) {
      return false;
    }

    // Только смена кассира — список строк ПД не менялся, обновляем только статистику.
    if (pdEvents.isEmpty &&
        legalEvents.isEmpty &&
        events.every((e) => e.entityType == 'cashier_shift')) {
      return true;
    }

    final patchedDocIds = <int>{};
    for (final e in pdEvents) {
      final id = e.entityId is int
          ? e.entityId as int
          : int.tryParse('${e.entityId}');
      if (id != null) patchedDocIds.add(id);
    }
    final uncoveredCashierOp = events.any((e) =>
        e.entityType == 'cashier_operation' &&
        (e.parentId == null || !patchedDocIds.contains(e.parentId)));
    if (uncoveredCashierOp) return false;

    var current = List<Map<String, dynamic>>.from(_documents);
    for (final ev in pdEvents) {
      if (!RealtimeListPatcher.canPatchWindow(ev, _loadedDocIds)) return false;
      if (ev.action == RealtimeAction.update) {
        if (const {'debt_end', 'total_paid', 'total_charged'}.contains(_sortBy)) return false;
        final before = current.where((m) => m['id'].toString() == ev.entityId).firstOrNull;
        final data = ev.entityData!;
        if (before == null || const ['account_id', 'location_id', 'period_date',
            'address', 'account_number', 'fio'].any((key) =>
            data.containsKey(key) && data[key] != before[key])) {
          return false;
        }
      }
      final patched = RealtimeListPatcher.applyMaps(
        current,
        ev,
        matchesFilter: _matchesDocFilters,
      );
      if (patched == null) return false;
      current = patched;
    }

    for (final ev in legalEvents) {
      final ed = ev.entityData;
      if (ed == null) return false;
      final accId = _extractLegalEventAccountId(ev);
      if (accId == null) return false;
      final summary = LegalCaseSummary.fromJson(ed);
      final normalized = summary.toJson();
      final isActiveDecision = summary.isActiveCourtDecision;

      var matchedAny = false;
      final next = <Map<String, dynamic>>[];
      for (final doc in current) {
        if ((doc['account_id'] as num?)?.toInt() == accId) {
          matchedAny = true;
          final updated = Map<String, dynamic>.from(doc)
            ..['legal_case'] = normalized
            ..['has_court_decision'] = isActiveDecision;
          if (_matchesDocFilters(updated)) {
            next.add(updated);
          }
        } else {
          next.add(doc);
        }
      }
      // Если активен фильтр «Судебное решение» и у ЛС появилось решение, но строки
      // не было на экране — делаем silent reload, чтобы подгрузить этот ЛС.
      if (!matchedAny && _hasCourtDecision && isActiveDecision) {
        return false;
      }
      current = next;
    }

    final delta = current.length - _documents.length;
    if (_hasMore && delta != 0) return false;
    setState(() {
      _documents = current;
      _syncLoadedDocIds();
      _totalCount = (_totalCount + delta).clamp(0, 1 << 30);
      _nextSkip = (_nextSkip + delta).clamp(0, _totalCount);
    });
    return true;
  }

  void _syncLoadedDocIds() {
    _loadedDocIds
      ..clear()
      ..addAll(
        _documents
            .map((d) => (d['id'] as num?)?.toInt())
            .whereType<int>(),
      );
  }

  void _onListScroll() {
    if (!_listScrollController.hasClients) return;
    final pos = _listScrollController.position;
    final shouldShowTop = pos.pixels > 600;
    if (shouldShowTop != _showScrollToTop && mounted) {
      setState(() => _showScrollToTop = shouldShowTop);
    }
    if (_hasMore &&
        !_isLoading &&
        !_isLoadingMore &&
        _loadMoreError == null &&
        pos.maxScrollExtent - pos.pixels <= _prefetchThresholdPx) {
      _loadMoreDocuments();
    }
  }

  void _maybePrefetchIfViewportShort() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listScrollController.hasClients) return;
      final pos = _listScrollController.position;
      if (_hasMore &&
          !_isLoading &&
          !_isLoadingMore &&
          _loadMoreError == null &&
          pos.maxScrollExtent - pos.pixels <= _prefetchThresholdPx) {
        _loadMoreDocuments();
      }
    });
  }

  void _scrollToTop() {
    if (!_listScrollController.hasClients) return;
    _listScrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void initState() {
    super.initState();
    _listScrollController.addListener(_onListScroll);
    final periods = _loadPeriods();
    if (widget.openCourtOrder && (widget.accountId ?? 0) > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await periods;
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.accountRead)) return;
        await _exportFile('court-order');
      });
    }
    _loadLocations();
    _loadDocuments();

    // При возврате интернета или отправке офлайн-платежей автоматически
    // перечитываем свежие данные с сервера (в т.ч. изменения других пользователей).
    _wasOffline =
        ref.read(serverReachabilityProvider) == ServerReachability.unreachable;
    _reachabilitySub = ref.listenManual<ServerReachability>(
      serverReachabilityProvider,
      (prev, next) {
        if (next == ServerReachability.unreachable) {
          _wasOffline = true;
        } else if (next == ServerReachability.reachable && _wasOffline) {
          _wasOffline = false;
          if (mounted) {
            _loadPeriods();
            _loadLocations();
            _loadDocuments(preserveScroll: true);
          }
        }
      },
    );
    _outboxSyncSub = ref.listenManual<AsyncValue<OutboxSyncActivity>>(
      outboxSyncActivityProvider,
      (prev, next) {
        final act = next.value;
        if (act != null && !act.isSyncing && act.lastSyncedCount > 0 && mounted) {
          _loadDocuments(preserveScroll: true);
        }
      },
    );

    // Мгновенная синхронизация ПД, кассовых операций, смены кассира, ЛС, тарифов,
    // льгот, субсидий и доп. услуг: in-place патч строк без сброса скролла/фильтров
    // + один запрос сводки для всего пакета событий.
    subscribeRealtime(
      const {
        'payment_document',
        'cashier_operation',
        'cashier_shift',
        'account',
        'saved_location',
        'tariff',
        'subsidy',
        'benefit',
        'extra_service',
        'extra_service_subscriber',
        'account_extra_service',
        'billing_period',
        'gis_pd_payment_notice',
        'gis_pd_energy',
        'gis_pd_requisite',
        'gis_pd_service_status',
        'gis_pd_penalty',
        'gis_pd_debt',
        'legal_case',
        'receipt_reconcile',
      },
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) =>
            e.isBulkReload ||
            e.entityType == 'saved_location' ||
            (e.entityType == 'payment_document' &&
                (e.action == RealtimeAction.create ||
                    e.action == RealtimeAction.delete)))) {
          _loadPeriods();
          if (events.any((e) => e.isBulkReload || e.entityType == 'saved_location')) {
            _loadLocations();
          }
        }
        if (_tryPatchDocumentsInPlace(events)) {
          _loadStatistics();
          return;
        }
        _loadDocuments(preserveScroll: true);
      },
    );
  }

  @override
  void dispose() {
    _reachabilitySub?.close();
    _outboxSyncSub?.close();
    _searchDebounce?.cancel();
    _searchController.dispose();
    _listScrollController.removeListener(_onListScroll);
    _listScrollController.dispose();
    super.dispose();
  }

  Map<String, dynamic> _buildQueryParams() => buildPaymentDocumentsQueryParams(
        accountId: widget.accountId,
        periodDate: _selectedPeriod,
        locationId: _selectedLocationId,
        search: _searchController.text,
        sortBy: _sortBy,
        sortOrder: _sortOrder,
        hasDebt: _hasDebt,
        hasOverpayment: _hasOverpayment,
        hasCourtDecision: _hasCourtDecision,
        minDebt: _minDebt,
        maxDebt: _maxDebt,
      );

  Future<void> _loadPeriods() async {
    final request = ++_periodsRequest;
    try {
      final dio = ref.read(dioProvider);
      final response = await dio.get('/payment-documents/periods',
          queryParameters: {if (widget.accountId != null) 'account_id': widget.accountId});
      if (!mounted || request != _periodsRequest) return;
      if (response.statusCode == 200 && response.data is List && mounted) {
        setState(() => _periods = (response.data as List).map((e) => e.toString()).toList());
      }
    } catch (e) {
      debugPrint('Error loading periods: $e');
    }
  }

  Future<void> _loadLocations() async {
    final request = ++_locationsRequest;
    try {
      final dio = ref.read(dioProvider);
      final response = await dio.get('/payment-documents/locations');
      if (!mounted || request != _locationsRequest) return;
      if (response.statusCode == 200 && response.data is List) {
        final items = (response.data as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (mounted) setState(() => _locations = items);
      }
    } catch (e) {
      debugPrint('Error loading locations: $e');
    }
  }

  Future<void> _loadStatistics() async {
    final request = ++_statisticsRequest;
    try {
      final dio = ref.read(dioProvider);
      final response = await dio.get('/payment-documents/statistics', queryParameters: _buildQueryParams());
      if (!mounted || request != _statisticsRequest) return;
      if (response.statusCode == 200 && response.data is Map) {
        if (mounted) {
          setState(() => _stats = Map<String, dynamic>.from(response.data as Map));
        }
      }
    } catch (e) {
      debugPrint('Error loading stats: $e');
    }
  }

  Future<void> _loadDocuments({bool preserveScroll = false}) async {
    final requestId = ++_loadRequestId;
    _windowLoading = true;
    ++_statisticsRequest;
    final savedOffset =
        (preserveScroll && _listScrollController.hasClients) ? _listScrollController.offset : null;
    final fetchLimit = (preserveScroll && _documents.length > _pageSize)
        ? _documents.length.clamp(_pageSize, _maxPreserveReloadLimit)
        : _pageSize;

    if (!preserveScroll || _documents.isEmpty) {
      setState(() {
        _isLoading = true;
        _isLoadingMore = false;
        _loadMoreError = null;
        _error = null;
        _isNetworkError = false;
      });
    } else {
      setState(() {
        _isLoadingMore = false;
        _loadMoreError = null;
      });
    }

    try {
      final dio = ref.read(dioProvider);
      final params = _buildQueryParams();
      params['skip'] = 0;
      params['limit'] = fetchLimit;

      final response = await dio.get(
        '/payment-documents/',
        queryParameters: params,
        options: Options(receiveTimeout: const Duration(minutes: 5)),
      );

      if (!mounted || requestId != _loadRequestId) return;

      if (response.statusCode == 200 &&
          response.data is Map &&
          (response.data as Map)['items'] is List) {
        final data = Map<String, dynamic>.from(response.data as Map);
        final rawItems = data['items'] as List;
        final docs = <Map<String, dynamic>>[];
        final seenIds = <int>{};
        for (final raw in rawItems) {
          if (raw is! Map) continue;
          final map = Map<String, dynamic>.from(raw);
          final id = (map['id'] as num?)?.toInt();
          if (id != null && !seenIds.add(id)) continue;
          docs.add(map);
        }
        final fromCache = response.extra[offlineCacheExtraKey] == true;
        final savedAtRaw = response.extra[offlineCacheSavedAtExtraKey]?.toString();
        if (fromCache && docs.isEmpty && _documents.isNotEmpty && !_hasActiveFilters()) {
          setState(() {
            _servedFromCache = true;
            if (savedAtRaw != null) _cachedAt = DateTime.tryParse(savedAtRaw);
            _isLoading = false;
          });
        } else {
          final total = (data['total'] as num?)?.toInt() ?? docs.length;
          final consumed = rawItems.length;
          setState(() {
            _documents = docs;
            _loadedDocIds
              ..clear()
              ..addAll(seenIds);
            _totalCount = total;
            _nextSkip = consumed;
            _hasMore = consumed > 0 && consumed < total;
            _consecutiveEmptyAppends = 0;
            _loadMoreError = null;
            _isLoadingMore = false;
            _servedFromCache = fromCache;
            _cachedAt = savedAtRaw != null ? DateTime.tryParse(savedAtRaw) : null;
            _isLoading = false;
          });
        }
        if (savedOffset != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && requestId == _loadRequestId && _listScrollController.hasClients) {
              final maxExtent = _listScrollController.position.maxScrollExtent;
              _listScrollController.jumpTo(savedOffset.clamp(0.0, maxExtent));
            }
          });
        } else if (!preserveScroll) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_listScrollController.hasClients && _listScrollController.offset > 0) {
              _listScrollController.jumpTo(0.0);
            }
          });
        }
        _maybePrefetchIfViewportShort();
      } else {
        setState(() {
          _error = ErrorMessageMapper.genericFallback;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted || requestId != _loadRequestId) return;
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _isNetworkError = isNetworkError(e);
        _isLoading = false;
      });
    }

    if (mounted && requestId == _loadRequestId) {
      _windowLoading = false;
      _loadStatistics();
    }
  }

  /// Догружает следующую страницу документов по `skip`/`limit` без сброса скролла
  /// и с защитой от дублей и устаревших запросов.
  Future<void> _loadMoreDocuments() async {
    if (_windowLoading || _isLoading || _isLoadingMore || !_hasMore) return;
    final requestId = _loadRequestId;
    final skip = _nextSkip;

    setState(() {
      _isLoadingMore = true;
      _loadMoreError = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final params = _buildQueryParams();
      params['skip'] = skip;
      params['limit'] = _pageSize;

      final response = await dio.get(
        '/payment-documents/',
        queryParameters: params,
        options: Options(receiveTimeout: const Duration(minutes: 5)),
      );

      if (!mounted || requestId != _loadRequestId) return;

      if (response.statusCode == 200 &&
          response.data is Map &&
          (response.data as Map)['items'] is List) {
        final data = Map<String, dynamic>.from(response.data as Map);
        final rawItems = data['items'] as List;
        final appended = <Map<String, dynamic>>[];
        for (final raw in rawItems) {
          if (raw is! Map) continue;
          final map = Map<String, dynamic>.from(raw);
          final id = (map['id'] as num?)?.toInt();
          if (id != null && !_loadedDocIds.add(id)) continue;
          appended.add(map);
        }

        final nextSkip = skip + rawItems.length;
        final total = (data['total'] as num?)?.toInt() ?? (_documents.length + appended.length);
        final emptyStreak = appended.isEmpty ? _consecutiveEmptyAppends + 1 : 0;
        final hasMore = rawItems.isNotEmpty && nextSkip < total && emptyStreak < 2;

        setState(() {
          if (appended.isNotEmpty) {
            _documents = [..._documents, ...appended];
          }
          _nextSkip = nextSkip;
          _totalCount = total;
          _consecutiveEmptyAppends = emptyStreak;
          _hasMore = hasMore;
          _isLoadingMore = false;
          _loadMoreError = null;
        });
        if (hasMore) {
          _maybePrefetchIfViewportShort();
        }
      } else {
        setState(() {
          _isLoadingMore = false;
          _loadMoreError = ErrorMessageMapper.genericFallback;
        });
      }
    } catch (e) {
      if (!mounted || requestId != _loadRequestId) return;
      setState(() {
        _isLoadingMore = false;
        _loadMoreError = ErrorMessageMapper.map(e);
      });
    }
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _loadDocuments();
    });
  }

  Future<void> _exportFile(String format) async {
    // Для досудебных — показываем диалог настроек
    final isDosudebnoye = format == 'dosudebnoye' || format == 'obshee-dosudebnoye';
    final isCourtOrder = format == 'court-order';
    Map<String, String> extraParams = {};

    if (widget.accountId != null && widget.accountId! <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Проверьте привязку лицевого счёта. Экспорт отменён.')),
      );
      return;
    }

    if ((isDosudebnoye || isCourtOrder) && _hasOverpayment) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Для документов о взыскании снимите фильтр переплаты.')),
      );
      return;
    }

    if (isDosudebnoye) {
      final result = await _showDosudebSettings(format);
      if (result == null || !mounted) return;
      extraParams = result;
    }

    if (isCourtOrder) {
      if (ref.read(isOfflineProvider)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Для расчёта долга и пеней требуется связь с сервером.')),
        );
        return;
      }
      final result = await _showCourtOrderSettings();
      if (result == null || !mounted) return;
      extraParams = result;
    }

    final extMap = {'excel': 'xlsx', 'baosna-xml': 'xml', 'baosna-json': 'json', 'baosna-xls': 'xlsx'};
    final fallbackExt = isCourtOrder
        ? (extraParams['output_format'] == 'single' ? 'docx' : 'zip')
        : (extMap[format] ?? 'pdf');
    final namePrefix = {
      'excel': 'payment_docs',
      'baosna-xml': 'baosna',
      'baosna-json': 'baosna',
      'baosna-xls': 'baosna',
      'pdf': 'payment_docs',
      'dosudebnoye': 'dosudebnoye',
      'obshee-dosudebnoye': 'obshee_dosudebnoye',
      'court-order': 'court_orders',
    }[format] ?? 'export';
    final stamp = DateTime.now().millisecondsSinceEpoch;

    setState(() {
      _isExporting = true;
      _exportReceivedBytes = 0;
    });

    File? tempDownloadFile;
    var lastProgressUiUpdate = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      final dio = ref.read(dioProvider);
      final params = _buildQueryParams();
      params.addAll(extraParams);

      final localPdf = format == 'pdf' && ref.read(isOfflineProvider);
      if (kIsWeb || localPdf) {
        final response = await dio.get<List<int>>(
          '/payment-documents/export/$format',
          queryParameters: params,
          options: Options(
            responseType: ResponseType.bytes,
            receiveTimeout: const Duration(minutes: 30),
            extra: localPdf ? null : const {offlineBypassExtraKey: true},
            validateStatus: (code) => code != null && code != 401,
          ),
          onReceiveProgress: (received, _) {
            final now = DateTime.now();
            if (mounted &&
                now.difference(lastProgressUiUpdate).inMilliseconds >= 250) {
              lastProgressUiUpdate = now;
              setState(() => _exportReceivedBytes = received);
            }
          },
        );
        final statusCode = response.statusCode ?? 0;
        if (statusCode != 200) {
          throw DioException(
            requestOptions: response.requestOptions,
            response: response,
            type: DioExceptionType.badResponse,
          );
        }
        final actualExt = detectExportExtension(
          fallbackExt: fallbackExt,
          contentType: response.headers.value(Headers.contentTypeHeader),
          contentDisposition: response.headers.value('content-disposition'),
        );
        final limitWarning =
            response.headers.value('x-court-order-limit-warning');
        final defaultName = '${namePrefix}_$stamp.$actualExt';
        await FileExportHelper.exportBytes(
          bytes: Uint8List.fromList(response.data ?? const <int>[]),
          fileName: defaultName,
          mimeType: exportMimeTypeForExt(actualExt),
          subject: defaultName,
        );
        if (mounted) {
          _showExportCompletionNotices(
            successText: '✅ Скачано: $defaultName',
            isCourtOrder: isCourtOrder,
            limitWarningHeader: limitWarning,
            markedPretrialSent: extraParams['mark_pretrial_sent'] == 'true',
          );
        }
        return;
      }

      // Потоковая загрузка напрямую на диск — не держит сотни МБ в RAM
      // даже на выгрузках в 100 000+ должников.
      final tempDir = await getTemporaryDirectory();
      tempDownloadFile = File('${tempDir.path}/${namePrefix}_$stamp.part');

      final response = await dio.download(
        '/payment-documents/export/$format',
        tempDownloadFile.path,
        queryParameters: params,
        deleteOnError: true,
        options: Options(
          // Per-chunk таймаут: пока сервер шлёт чанки, даже 100 000 должников
          // догружаются без обрыва; 401 идёт в AuthInterceptor для refresh.
          receiveTimeout: const Duration(minutes: 30),
          extra: const {offlineBypassExtraKey: true},
          validateStatus: (code) => code != null && code != 401,
        ),
        onReceiveProgress: (received, _) {
          final now = DateTime.now();
          if (mounted &&
              now.difference(lastProgressUiUpdate).inMilliseconds >= 250) {
            lastProgressUiUpdate = now;
            setState(() => _exportReceivedBytes = received);
          }
        },
      );

      final statusCode = response.statusCode ?? 0;
      if (statusCode != 200) {
        List<int>? errorBytes;
        if (await tempDownloadFile.exists()) {
          final len = await tempDownloadFile.length();
          if (len > 0 && len <= 65536) {
            errorBytes = await tempDownloadFile.readAsBytes();
          }
        }
        throw DioException(
          requestOptions: response.requestOptions,
          response: Response(
            requestOptions: response.requestOptions,
            statusCode: statusCode,
            data: errorBytes,
            headers: response.headers,
          ),
          type: DioExceptionType.badResponse,
        );
      }

      // Определяем реальное расширение из заголовков сервера:
      // большие досудебные и объединённый приказ приходят как .zip с томами.
      final actualExt = detectExportExtension(
        fallbackExt: fallbackExt,
        contentType: response.headers.value(Headers.contentTypeHeader),
        contentDisposition: response.headers.value('content-disposition'),
      );
      final limitWarning =
          response.headers.value('x-court-order-limit-warning');
      final defaultName = '${namePrefix}_$stamp.$actualExt';

      // iOS/Android: переименовываем temp-файл с правильным расширением и шарим
      if (AppPlatform.isMobile) {
        final shareFile = File('${tempDir.path}/$defaultName');
        if (await shareFile.exists()) await shareFile.delete();
        await tempDownloadFile.rename(shareFile.path);
        tempDownloadFile = null; // файл остаётся для Share Sheet

        if (!mounted) return;
        final box = context.findRenderObject() as RenderBox?;
        final shareOrigin = box != null
            ? box.localToGlobal(Offset.zero) & box.size
            : const Rect.fromLTWH(0, 0, 100, 100);
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(shareFile.path, mimeType: exportMimeTypeForExt(actualExt))],
            subject: defaultName,
            sharePositionOrigin: shareOrigin,
          ),
        );
        if (mounted) {
          _showExportCompletionNotices(
            successText: null,
            isCourtOrder: isCourtOrder,
            limitWarningHeader: limitWarning,
            markedPretrialSent: extraParams['mark_pretrial_sent'] == 'true',
          );
        }
        return;
      }

      // macOS / Windows / Linux: диалог «Сохранить как» + копирование без загрузки в RAM
      String? savePath;
      try {
        savePath = await FilePicker.saveFile(
          dialogTitle: 'Сохранить $namePrefix',
          fileName: defaultName,
        );
      } catch (_) {
        try {
          final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Выберите папку');
          if (dir != null) savePath = '$dir/$defaultName';
        } catch (_) {}
      }

      if (savePath == null) return;

      final filePath = savePath.endsWith('.$actualExt') ? savePath : '$savePath.$actualExt';
      await tempDownloadFile.copy(filePath);

      if (mounted) {
        _showExportCompletionNotices(
          successText: '✅ Сохранено: $filePath',
          isCourtOrder: isCourtOrder,
          limitWarningHeader: limitWarning,
          markedPretrialSent: extraParams['mark_pretrial_sent'] == 'true',
        );
      }
    } catch (e) {
      debugPrint('❌ [Export] $format error: $e');
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text('❌ Ошибка экспорта: ${_exportErrorText(e)}'),
            backgroundColor: AppTheme.red(context),
            duration: const Duration(seconds: 7),
            action: SnackBarAction(
              label: 'OK',
              textColor: Colors.white,
              onPressed: () {},
            ),
          ),
        );
      }
    } finally {
      if (tempDownloadFile != null) {
        try {
          if (await tempDownloadFile.exists()) {
            await tempDownloadFile.delete();
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _isExporting = false;
          _exportReceivedBytes = 0;
        });
      }
    }
  }

  /// Текст ошибки экспорта (делегирует чистой [formatPaymentExportError]).
  String _exportErrorText(Object error) => formatPaymentExportError(error);

  void _showExportCompletionNotices({
    required String? successText,
    required bool isCourtOrder,
    required String? limitWarningHeader,
    required bool markedPretrialSent,
  }) {
    final messenger = ScaffoldMessenger.of(context);
    final hasLimitWarning = isCourtOrder &&
        limitWarningHeader != null &&
        limitWarningHeader.trim().isNotEmpty;

    if (hasLimitWarning) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${successText != null ? '$successText\n' : ''}'
            '⚠️ Внимание: сумма требований по части ЛС превышает 500 000 ₽ '
            '(предел приказного производства по ч. 1 ст. 121 ГПК РФ — требуется исковое заявление).',
          ),
          backgroundColor: AppTheme.orange(context),
          duration: const Duration(seconds: 9),
          action: SnackBarAction(
            label: 'OK',
            textColor: Colors.white,
            onPressed: () {},
          ),
        ),
      );
    } else if (successText != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(successText),
          duration: const Duration(seconds: 5),
          action: SnackBarAction(label: 'OK', onPressed: () {}),
        ),
      );
    }

    if (markedPretrialSent) {
      unawaited(_loadDocuments(preserveScroll: true));
    }
  }

  void _submitLegalExport(BuildContext ctx, Map<String, String> params) {
    final error = validateLegalExportParams(
      params,
      selectedPeriodIso: _selectedPeriod,
      hasCourtDecision: _hasCourtDecision,
    );
    if (error == null) {
      Navigator.pop(ctx, params);
      return;
    }
    showDialog<void>(
      context: ctx,
      builder: (context) => AlertDialog(
        title: const Text('Проверьте параметры'),
        content: Text(error),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Исправить')),
        ],
      ),
    );
  }

  Future<Map<String, String>?> _showDosudebSettings(String format) async {
    // Загружаем ВСЕ реквизиты организаций
    List<Map<String, dynamic>> allRequisites = [];
    Map<String, dynamic> defaults = {};
    final dio = ref.read(dioProvider);
    
    // Пробуем загрузить реквизиты
    try {
      final resp = await dio.get('/org-requisites/');
      if (resp.statusCode == 200 && resp.data is List) {
        allRequisites = (resp.data as List).map<Map<String, dynamic>>((e) => Map<String, dynamic>.from(e)).toList();
      }
    } catch (e) {
      debugPrint('⚠️ org-requisites failed: $e');
    }

    // Если нет реквизитов — пробуем management-companies
    if (allRequisites.isEmpty) {
      try {
        if (!mounted) return null;
        final companies = await readDirectoryRows(
          dio,
          '/management-companies/',
          isCurrent: () => mounted,
        );
        if (companies.isNotEmpty) {
          allRequisites = companies.map<Map<String, dynamic>>((m) {
            // Маппим поля management_company → org_requisites формат
            return {
              'id': m['id'],
              'org_name': m['name'] ?? '',
              'director_name': m['director'] ?? '',
              'director_title': 'Генеральный директор',
              'city': m['city'] ?? '',
              'bik': '',
              'account_number': '',
              'inn': m['inn'] ?? '',
              'kpp': m['kpp'] ?? '',
              'ogrn': m['ogrn'] ?? '',
              'bank_name': '',
              'corr_account': '',
              'is_default': 0,
            };
          }).toList();
        }
      } catch (e) {
        debugPrint('⚠️ management-companies failed: $e');
      }
    }
    
    debugPrint('📋 Loaded ${allRequisites.length} requisites');

    // Найдём default
    for (final r in allRequisites) {
      if (r['is_default'] == 1) { defaults = r; break; }
    }
    if (defaults.isEmpty && allRequisites.isNotEmpty) {
      defaults = allRequisites.first;
    }

    final todayRu = formatRuDate(DateTime.now());
    final noticeDateCtrl = TextEditingController(text: todayRu);
    final deadlineCtrl = TextEditingController(
      text: computeDefaultDosudebDeadline(todayRu),
    );
    bool deadlineManuallyEdited = false;

    final orgNameCtrl = TextEditingController(
      text: sanitizeExportField(defaults['org_name']?.toString()),
    );
    final directorTitleCtrl = TextEditingController(
      text: sanitizeExportField(defaults['director_title']?.toString()).isNotEmpty
          ? sanitizeExportField(defaults['director_title']?.toString())
          : 'Генеральный директор',
    );
    final directorNameCtrl = TextEditingController(
      text: sanitizeExportField(defaults['director_name']?.toString()),
    );
    final cityCtrl = TextEditingController(
      text: sanitizeExportField(defaults['city']?.toString()),
    );

    final requisitesCtrl = TextEditingController(
      text: buildOrgRequisitesExportText(defaults),
    );

    String? selectedReqId = defaults['id']?.toString();

    final isPersonal = format == 'dosudebnoye';
    final title = isPersonal ? 'Досудебное (личное)' : 'Досудебное (общее)';
    final canUpdateLegal = ref
        .read(permissionStateProvider)
        .hasPermission(PermissionKey.legalCaseUpdate);

    bool excludePromises = true;
    bool excludePayers = true;
    bool excludeCourtDecisions = false;
    bool maskFio = false;
    bool markPretrialSent = false;
    final excludeFioCtrl = TextEditingController();

    // Выше были запросы реквизитов — экран мог закрыться за это время.
    if (!mounted) return null;

    return showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('⚖️ $title'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Выбор организации — сверху
                if (allRequisites.isNotEmpty) ...[
                  InkWell(
                    onTap: () async {
                      final selected = await showDialog<Map<String, dynamic>>(
                        context: ctx,
                        builder: (dialogCtx) {
                          String searchText = '';
                          return StatefulBuilder(
                            builder: (dialogCtx, setSearchState) {
                              final filtered = allRequisites.where((r) {
                                final name = (r['org_name'] ?? '').toString().toLowerCase();
                                return name.contains(searchText.toLowerCase());
                              }).toList();

                              Future<void> openOrgForm({Map<String, dynamic>? existing}) async {
                                final nc = TextEditingController(text: existing?['org_name'] ?? '');
                                final dtc = TextEditingController(text: existing?['director_title'] ?? 'Генеральный директор');
                                final dnc = TextEditingController(text: existing?['director_name'] ?? '');
                                final cc = TextEditingController(text: existing?['city'] ?? '');
                                final bikc = TextEditingController(text: existing?['bik'] ?? '');
                                final acc = TextEditingController(text: existing?['account_number'] ?? '');
                                final innc = TextEditingController(text: existing?['inn'] ?? '');
                                final kppc = TextEditingController(text: existing?['kpp'] ?? '');
                                final ogrnc = TextEditingController(text: existing?['ogrn'] ?? '');
                                final bnc = TextEditingController(text: existing?['bank_name'] ?? '');
                                final corc = TextEditingController(text: existing?['corr_account'] ?? '');

                                final saved = await showDialog<Map<String, dynamic>>(
                                  context: dialogCtx,
                                  builder: (formCtx) => AlertDialog(
                                    title: Text(existing != null ? 'Редактировать организацию' : 'Новая организация'),
                                    content: SingleChildScrollView(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          TextField(controller: nc, decoration: const InputDecoration(labelText: 'Название *')),
                                          const SizedBox(height: 8),
                                          TextField(controller: dtc, decoration: const InputDecoration(labelText: 'Должность руководителя')),
                                          const SizedBox(height: 8),
                                          TextField(controller: dnc, decoration: const InputDecoration(labelText: 'ФИО руководителя')),
                                          const SizedBox(height: 8),
                                          TextField(controller: cc, decoration: const InputDecoration(labelText: 'Город')),
                                          const SizedBox(height: 12),
                                          const Text('Реквизиты', style: TextStyle(fontWeight: FontWeight.w700)),
                                          const SizedBox(height: 8),
                                          TextField(controller: innc, decoration: const InputDecoration(labelText: 'ИНН')),
                                          const SizedBox(height: 8),
                                          TextField(controller: kppc, decoration: const InputDecoration(labelText: 'КПП')),
                                          const SizedBox(height: 8),
                                          TextField(controller: ogrnc, decoration: const InputDecoration(labelText: 'ОГРН')),
                                          const SizedBox(height: 8),
                                          TextField(controller: bikc, decoration: const InputDecoration(labelText: 'БИК')),
                                          const SizedBox(height: 8),
                                          TextField(controller: acc, decoration: const InputDecoration(labelText: 'Расчётный счёт')),
                                          const SizedBox(height: 8),
                                          TextField(controller: bnc, decoration: const InputDecoration(labelText: 'Банк')),
                                          const SizedBox(height: 8),
                                          TextField(controller: corc, decoration: const InputDecoration(labelText: 'Корр. счёт')),
                                        ],
                                      ),
                                    ),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(formCtx), child: const Text('Отмена')),
                                      FilledButton(
                                        onPressed: () async {
                                          if (nc.text.trim().isEmpty) return;
                                          final body = {
                                            'org_name': nc.text.trim(),
                                            'director_title': dtc.text.trim(),
                                            'director_name': dnc.text.trim(),
                                            'city': cc.text.trim(),
                                            'bik': bikc.text.trim(),
                                            'account_number': acc.text.trim(),
                                            'inn': innc.text.trim(),
                                            'kpp': kppc.text.trim(),
                                            'ogrn': ogrnc.text.trim(),
                                            'bank_name': bnc.text.trim(),
                                            'corr_account': corc.text.trim(),
                                          };
                                          try {
                                            if (existing != null && existing['id'] != null) {
                                              await dio.put(
                                                '/org-requisites/${existing['id']}',
                                                data: body,
                                                options: offlineWriteOptions(
                                                  ifUnmodifiedSince: serverVersionOf(existing),
                                                ),
                                              );
                                            } else {
                                              await dio.post('/org-requisites/', data: body);
                                            }
                                            // Перезагружаем список
                                            final resp = await dio.get('/org-requisites/');
                                            if (resp.statusCode == 200 && resp.data is List) {
                                              allRequisites.clear();
                                              allRequisites.addAll((resp.data as List).map<Map<String, dynamic>>((e) => Map<String, dynamic>.from(e)));
                                            }
                                            if (formCtx.mounted) Navigator.pop(formCtx, body);
                                          } catch (e) {
                                            if (!formCtx.mounted) return;
                                            await showDialog<void>(
                                              context: formCtx,
                                              builder: (errorCtx) => AlertDialog(
                                                title: const Text('Не удалось сохранить реквизиты'),
                                                content: Text(ErrorMessageMapper.map(e)),
                                                actions: [
                                                  TextButton(
                                                    onPressed: () => Navigator.pop(errorCtx),
                                                    child: const Text('Закрыть'),
                                                  ),
                                                ],
                                              ),
                                            );
                                          }
                                        },
                                        child: Text(existing != null ? 'Сохранить' : 'Создать'),
                                      ),
                                    ],
                                  ),
                                );
                                if (saved != null && dialogCtx.mounted) {
                                  setSearchState(() {});
                                }
                              }

                              return AlertDialog(
                                title: Row(
                                  children: [
                                    const Expanded(child: Text('Организации')),
                                    IosCircleIconButton(
                                      icon: Icons.add_circle_rounded,
                                      iconColor: AppTheme.green(dialogCtx),
                                      tooltip: 'Добавить организацию',
                                      onPressed: () => openOrgForm(),
                                    ),
                                  ],
                                ),
                                content: SizedBox(
                                  width: double.maxFinite,
                                  height: 400,
                                  child: Column(
                                    children: [
                                      TextField(
                                        autofocus: true,
                                        decoration: const InputDecoration(
                                          hintText: 'Поиск...',
                                          prefixIcon: Icon(Icons.search_rounded),
                                        ),
                                        onChanged: (v) => setSearchState(() => searchText = v),
                                      ),
                                      const SizedBox(height: 8),
                                      Expanded(
                                        child: ListView.builder(
                                          itemCount: filtered.length,
                                          itemBuilder: (_, i) {
                                            final r = filtered[i];
                                            final isSelected = r['id']?.toString() == selectedReqId;
                                            return ListTile(
                                              dense: true,
                                              selected: isSelected,
                                              leading: Icon(Icons.business_rounded, color: isSelected ? AppTheme.accent(dialogCtx) : Colors.grey),
                                              title: Text(r['org_name'] ?? '-', style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                                              subtitle: r['director_name'] != null && r['director_name'].toString().isNotEmpty
                                                  ? Text(r['director_name'], style: const TextStyle(fontSize: 12))
                                                  : null,
                                              trailing: IosCircleIconButton(
                                                icon: Icons.edit_rounded,
                                                tooltip: 'Редактировать',
                                                size: 30,
                                                iconSize: 16,
                                                onPressed: () => openOrgForm(existing: r),
                                              ),
                                              onTap: () => Navigator.pop(dialogCtx, r),
                                            );
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      );
                      if (selected != null && ctx.mounted) {
                        setDialogState(() {
                          selectedReqId = selected['id']?.toString();
                          orgNameCtrl.text = sanitizeExportField(selected['org_name']?.toString());
                          final dirTitle = sanitizeExportField(selected['director_title']?.toString());
                          directorTitleCtrl.text = dirTitle.isNotEmpty ? dirTitle : 'Генеральный директор';
                          directorNameCtrl.text = sanitizeExportField(selected['director_name']?.toString());
                          cityCtrl.text = sanitizeExportField(selected['city']?.toString());
                          requisitesCtrl.text = buildOrgRequisitesExportText(selected);
                        });
                      }
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Организация',
                        prefixIcon: Icon(Icons.business_rounded),
                        suffixIcon: Icon(Icons.chevron_right_rounded),
                      ),
                      child: Text(
                        orgNameCtrl.text.isNotEmpty ? orgNameCtrl.text : 'Выберите организацию',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          color: orgNameCtrl.text.isNotEmpty ? null : Colors.grey,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: noticeDateCtrl,
                  onChanged: (val) {
                    if (!deadlineManuallyEdited && parseRuDate(val) != null) {
                      deadlineCtrl.text = computeDefaultDosudebDeadline(val);
                    }
                  },
                  decoration: const InputDecoration(
                    labelText: 'Дата составления',
                    hintText: 'дд.мм.гггг',
                    prefixIcon: Icon(Icons.calendar_today_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: deadlineCtrl,
                  onChanged: (_) => deadlineManuallyEdited = true,
                  decoration: const InputDecoration(
                    labelText: 'Срок оплаты (до)',
                    hintText: 'Авто: дата составления + 15 дней',
                    prefixIcon: Icon(Icons.timer_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: orgNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Название организации',
                    hintText: 'Подставляется из реквизитов организации',
                    prefixIcon: Icon(Icons.business_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: directorTitleCtrl,
                  decoration: const InputDecoration(labelText: 'Должность', prefixIcon: Icon(Icons.badge_rounded)),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: directorNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'ФИО руководителя',
                    hintText: 'Фамилия И.О.',
                    prefixIcon: Icon(Icons.person_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                if (isPersonal) ...[
                  TextField(
                    controller: cityCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Город',
                      hintText: 'Напр. г. Махачкала',
                      prefixIcon: Icon(Icons.location_city_rounded),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: requisitesCtrl,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Реквизиты для оплаты (ИНН, КПП, ОГРН, БИК, Р/с)',
                    prefixIcon: Icon(Icons.account_balance_rounded),
                    alignLabelWithHint: true,
                  ),
                ),
                // Фильтры исключений — внизу
                const SizedBox(height: 12),
                IosGlassCard(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Параметры и защита от ошибок', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                      const SizedBox(height: 4),
                      SwitchListTile.adaptive(
                        value: excludePromises,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Исключить обещавших', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Кто обещал оплатить', style: TextStyle(fontSize: 11.5)),
                        onChanged: (v) => setDialogState(() => excludePromises = v),
                      ),
                      SwitchListTile.adaptive(
                        value: excludePayers,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Исключить плательщиков', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Кто ежемесячно платит', style: TextStyle(fontSize: 11.5)),
                        onChanged: (v) => setDialogState(() => excludePayers = v),
                      ),
                      SwitchListTile.adaptive(
                        key: const ValueKey('dosudeb_exclude_court_decisions'),
                        value: excludeCourtDecisions,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Исключить с активным судебным решением', style: TextStyle(fontSize: 13)),
                        subtitle: const Text('Не включать ЛС со статусом «Есть судебное решение»', style: TextStyle(fontSize: 11.5)),
                        onChanged: (v) => setDialogState(() => excludeCourtDecisions = v),
                      ),
                      if (!isPersonal)
                        SwitchListTile.adaptive(
                          key: const ValueKey('dosudeb_mask_fio'),
                          value: maskFio,
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Частично скрыть ФИО', style: TextStyle(fontSize: 13)),
                          subtitle: const Text('В списке остаются адреса и суммы долга. Не размещайте его в открытом доступе.', style: TextStyle(fontSize: 11.5)),
                          onChanged: (v) => setDialogState(() => maskFio = v),
                        ),
                      if (isPersonal && canUpdateLegal)
                        SwitchListTile.adaptive(
                          key: const ValueKey('dosudeb_mark_pretrial_sent'),
                          value: markPretrialSent,
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Отметить этап «Отправлено досудебное уведомление» у выгруженных ЛС',
                            style: TextStyle(fontSize: 13),
                          ),
                          subtitle: const Text(
                            'Автоматически переведёт ЛС на Этап 1 воронки взыскания',
                            style: TextStyle(fontSize: 11.5),
                          ),
                          onChanged: (v) => setDialogState(() => markPretrialSent = v),
                        ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: excludeFioCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Исключить по ФИО',
                          hintText: 'Иванов И.И., Петров',
                          prefixIcon: Icon(Icons.person_off_rounded),
                          helperText: 'Через запятую. Частичное совпадение.',
                          helperMaxLines: 2,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton.icon(
              icon: const Icon(Icons.picture_as_pdf),
              label: const Text('Сформировать'),
              onPressed: () {
                final cleanExcludeFio = sanitizeExportField(excludeFioCtrl.text);
                _submitLegalExport(ctx, {
                  'deadline': sanitizeExportField(deadlineCtrl.text),
                  'org_name': sanitizeExportField(orgNameCtrl.text),
                  'director_title': sanitizeExportField(directorTitleCtrl.text),
                  'director_name': sanitizeExportField(directorNameCtrl.text),
                  'notice_date': sanitizeExportField(noticeDateCtrl.text),
                  if (isPersonal) 'city': sanitizeExportField(cityCtrl.text),
                  'requisites': sanitizeExportField(requisitesCtrl.text, keepNewlines: true),
                  'exclude_promises': excludePromises.toString(),
                  'exclude_payers': excludePayers.toString(),
                  'exclude_court_decisions': excludeCourtDecisions.toString(),
                  if (!isPersonal) 'mask_fio': maskFio.toString(),
                  if (isPersonal && canUpdateLegal)
                    'mark_pretrial_sent': markPretrialSent.toString(),
                  if (cleanExcludeFio.isNotEmpty)
                    'exclude_fio': cleanExcludeFio,
                });
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<Map<String, String>?> _showCourtOrderSettings() async {
    // Загружаем реквизиты организации
    List<Map<String, dynamic>> allRequisites = [];
    Map<String, dynamic> defaults = {};
    final dio = ref.read(dioProvider);

    try {
      final resp = await dio.get('/org-requisites/');
      if (resp.statusCode == 200 && resp.data is List) {
        allRequisites = (resp.data as List).map<Map<String, dynamic>>((e) => Map<String, dynamic>.from(e)).toList();
      }
    } catch (_) {}

    for (final r in allRequisites) {
      if (r['is_default'] == 1) { defaults = r; break; }
    }
    if (defaults.isEmpty && allRequisites.isNotEmpty) defaults = allRequisites.first;

    final defaultPeriod = computeDefaultCourtOrderPeriod(
      selectedPeriodIso: _selectedPeriod,
      availablePeriodsIso: _periods,
    );

    final orgNameCtrl = TextEditingController(
      text: sanitizeExportField(defaults['org_name']?.toString()),
    );
    final directorTitleCtrl = TextEditingController(
      text: sanitizeExportField(defaults['director_title']?.toString()).isNotEmpty
          ? sanitizeExportField(defaults['director_title']?.toString())
          : 'Генеральный директор',
    );
    final directorNameCtrl = TextEditingController(
      text: sanitizeExportField(defaults['director_name']?.toString()),
    );
    final cityCtrl = TextEditingController(
      text: sanitizeExportField(defaults['city']?.toString()),
    );
    final orgAddressCtrl = TextEditingController(text: sanitizeExportField(defaults['address']?.toString()));
    final orgInnCtrl = TextEditingController(text: sanitizeExportField(defaults['inn']?.toString()));
    final orgOgrnCtrl = TextEditingController(text: sanitizeExportField(defaults['ogrn']?.toString()));
    final bankNameCtrl = TextEditingController(text: sanitizeExportField(defaults['bank_name']?.toString()));
    final bikCtrl = TextEditingController(text: sanitizeExportField(defaults['bik']?.toString()));
    final bankAccountCtrl = TextEditingController(text: sanitizeExportField(defaults['account_number']?.toString()));
    final corrAccountCtrl = TextEditingController(text: sanitizeExportField(defaults['corr_account']?.toString()));
    final courtNameCtrl = TextEditingController();
    final courtAddressCtrl = TextEditingController(
      text: sanitizeExportField(defaults['city']?.toString()),
    );
    final contractDateCtrl = TextEditingController();
    final tariffCtrl = TextEditingController();
    final periodFromCtrl = TextEditingController(text: defaultPeriod.periodFrom);
    final periodToCtrl = TextEditingController(text: defaultPeriod.periodTo);
    final representativeCtrl = TextEditingController();

    int? selectedReqId = defaults.isNotEmpty ? (defaults['id'] as int?) : null;
    final personal = widget.accountId != null;
    String outputFormat = personal ? 'single' : 'zip';
    bool excludePromises = !personal;
    bool excludePayers = !personal;
    bool excludeCourtDecisions = false;
    final excludeFioCtrl = TextEditingController();

    // ── Настройки расчёта пени ──
    // По умолчанию включён пресет ЖКУ по ч. 14 ст. 155 ЖК РФ:
    // 30 льготных дней, 1/300 -> 1/130 с 91-го дня, кап ставки ЦБ 9,5% (ПП РФ № 474/329)
    // и помесячный FIFO-расчёт пеней по неоплаченным периодам ПД.
    bool useJkuPreset = true;
    String penaltyFraction = '1/300';
    String penaltyRateMode = 'JKU';
    bool penaltyJkuProgressive = true;
    bool penaltyGrace = true;
    bool penaltyCap95 = true;
    bool useMonthlyJkuPenalties = true;
    bool penaltyMoratorium = true;
    bool partialAuto = true;
    final penaltyRateDateCtrl = TextEditingController();
    final penaltyStartCtrl = TextEditingController();
    final partialDateCtrl = TextEditingController();
    final partialAmountCtrl = TextEditingController();

    void syncPresetFlag() {
      useJkuPreset = penaltyFraction == '1/300' &&
          penaltyRateMode == 'JKU' &&
          penaltyGrace &&
          penaltyJkuProgressive &&
          penaltyCap95 &&
          penaltyMoratorium &&
          useMonthlyJkuPenalties;
    }

    void fillFromRequisites(Map<String, dynamic> r, void Function(void Function()) setState) {
      orgNameCtrl.text = sanitizeExportField(r['org_name'] as String?);
      directorTitleCtrl.text = sanitizeExportField(r['director_title'] as String?);
      directorNameCtrl.text = sanitizeExportField(r['director_name'] as String?);
      cityCtrl.text = sanitizeExportField(r['city'] as String?);
      orgAddressCtrl.text = sanitizeExportField(r['address'] as String?);
      orgInnCtrl.text = sanitizeExportField(r['inn'] as String?);
      orgOgrnCtrl.text = sanitizeExportField(r['ogrn'] as String?);
      bankNameCtrl.text = sanitizeExportField(r['bank_name'] as String?);
      bikCtrl.text = sanitizeExportField(r['bik'] as String?);
      bankAccountCtrl.text = sanitizeExportField(r['account_number'] as String?);
      corrAccountCtrl.text = sanitizeExportField(r['corr_account'] as String?);
      selectedReqId = r['id'] as int?;
      setState(() {});
    }

    // Выше был запрос реквизитов — экран мог закрыться за это время.
    if (!mounted) return null;

    return showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Заявление о вынесении судебного приказа'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (personal) ...[
                    Text(
                      [
                        'Л/С ${widget.accountNumber ?? widget.accountId}',
                        if ((widget.fio ?? '').isNotEmpty) widget.fio!,
                      ].join(' · '),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'В расчёт войдут платежи по этому счёту. Копии заявления и приложений направьте должнику отдельно. '
                      'Формирование документа не отмечает подачу в суд.',
                      style: TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Container(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: AppTheme.accent(ctx).withAlpha(20),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppTheme.accent(ctx).withAlpha(70)),
                    ),
                    child: const Text(
                      'Паспорт, СНИЛС, ИНН, дата/место рождения, прописка и доля собственности '
                      'подтягиваются из досье жильца автоматически (приоритет — подтверждённые; '
                      'непроверенные анкеты подсвечены в списке пометкой «Анкета не проверена»).',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  const Text('Взыскатель', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  const SizedBox(height: 8),
                  if (allRequisites.length > 1) ...[
                    DropdownButtonFormField<int>(
                      initialValue: selectedReqId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Выбрать организацию',
                        isDense: true,
                        prefixIcon: Icon(Icons.business_rounded, size: 18),
                      ),
                      items: allRequisites.map((r) => DropdownMenuItem<int>(
                        value: r['id'] as int,
                        child: Text(
                          (r['org_name'] as String?) ?? '—',
                          overflow: TextOverflow.ellipsis,
                        ),
                      )).toList(),
                      onChanged: (id) {
                        if (id == null) return;
                        final r = allRequisites.firstWhere((e) => e['id'] == id, orElse: () => {});
                        if (r.isNotEmpty) fillFromRequisites(r, setDialogState);
                      },
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextField(controller: orgNameCtrl, decoration: const InputDecoration(labelText: 'Название (по ЕГРЮЛ)', isDense: true)),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: TextField(controller: orgInnCtrl, decoration: const InputDecoration(labelText: 'ИНН', isDense: true))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: orgOgrnCtrl, decoration: const InputDecoration(labelText: 'ОГРН', isDense: true))),
                  ]),
                  const SizedBox(height: 8),
                  TextField(controller: orgAddressCtrl, decoration: const InputDecoration(labelText: 'Юр. адрес', isDense: true)),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: TextField(controller: bankNameCtrl, decoration: const InputDecoration(labelText: 'Банк', isDense: true))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: bikCtrl, decoration: const InputDecoration(labelText: 'БИК', isDense: true))),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: TextField(controller: bankAccountCtrl, decoration: const InputDecoration(labelText: 'Р/с', isDense: true))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: corrAccountCtrl, decoration: const InputDecoration(labelText: 'К/с', isDense: true))),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: TextField(controller: directorTitleCtrl, decoration: const InputDecoration(labelText: 'Должность', isDense: true))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: directorNameCtrl, decoration: const InputDecoration(labelText: 'ФИО руководителя', isDense: true))),
                  ]),

                  const SizedBox(height: 16),
                  const Text('Суд', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  const SizedBox(height: 8),
                  TextField(
                    controller: courtNameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Судебный участок',
                      hintText: 'Напр.: судебного участка № ...',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: courtAddressCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Адрес суда',
                      hintText: 'Город, улица, дом суда',
                      isDense: true,
                    ),
                  ),

                  const SizedBox(height: 16),
                  const Text('Параметры расчёта', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: contractDateCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Дата договора',
                          hintText: 'дд.мм.гггг (опционально)',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: tariffCtrl, decoration: const InputDecoration(labelText: 'Содержание, ₽/м²', hintText: 'Необязательно', isDense: true), keyboardType: const TextInputType.numberWithOptions(decimal: true))),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: TextField(controller: periodFromCtrl, decoration: const InputDecoration(labelText: 'Период с', hintText: 'дд.мм.гггг', isDense: true))),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: periodToCtrl, decoration: const InputDecoration(labelText: 'Период по', hintText: 'дд.мм.гггг', isDense: true))),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: representativeCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Представитель (опц.)',
                          hintText: 'Пусто — подпись руководителя',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: TextField(controller: cityCtrl, decoration: const InputDecoration(labelText: 'Город', isDense: true))),
                  ]),

                  const SizedBox(height: 16),
                  const Text(
                    'Проверьте, что срок оплаты за последний месяц уже истёк. С марта 2026 года срок оплаты по общему правилу наступает 15-го числа следующего месяца.',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  const Text('Расчёт пени', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  const SizedBox(height: 6),
                  SwitchListTile.adaptive(
                    key: const ValueKey('court_order_jku_preset_switch'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'По ст. 155 ч. 14 ЖК РФ (льгота 30 дн., 1/300 → 1/130, кап ставки ЦБ 9,5%, помесячный расчёт)',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Ставка на дату оплаты, для остатка на дату расчёта. Учитываются моратории.',
                      style: TextStyle(fontSize: 11.5),
                    ),
                    value: useJkuPreset,
                    onChanged: (v) => setDialogState(() {
                      useJkuPreset = v;
                      if (v) {
                        penaltyFraction = '1/300';
                        penaltyRateMode = 'JKU';
                        penaltyGrace = true;
                        penaltyJkuProgressive = true;
                        penaltyCap95 = true;
                        penaltyMoratorium = true;
                        useMonthlyJkuPenalties = true;
                        penaltyStartCtrl.clear();
                      } else {
                        penaltyRateMode = 'PDS';
                        penaltyMoratorium = false;
                        penaltyGrace = false;
                        penaltyJkuProgressive = false;
                        penaltyCap95 = false;
                        useMonthlyJkuPenalties = false;
                      }
                    }),
                  ),
                  const SizedBox(height: 6),
                  Row(children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: penaltyFraction,
                        decoration: const InputDecoration(
                          labelText: 'Доля от ставки ЦБ',
                          isDense: true,
                        ),
                        items: const [
                          DropdownMenuItem(value: '1/300', child: Text('1/300')),
                          DropdownMenuItem(value: '1/130', child: Text('1/130')),
                          DropdownMenuItem(value: '1/150', child: Text('1/150')),
                        ],
                        onChanged: (v) => setDialogState(() {
                          penaltyFraction = v ?? '1/300';
                          syncPresetFlag();
                        }),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: penaltyStartCtrl,
                        enabled: !useMonthlyJkuPenalties,
                        decoration: InputDecoration(
                          labelText: 'Начало просрочки',
                          hintText: useMonthlyJkuPenalties ? 'По каждому месяцу' : 'Как период с',
                          isDense: true,
                        ),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: penaltyRateMode,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Применять процентную ставку',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(value: 'JKU', child: Text('на дату оплаты, для остатка на дату расчёта')),
                      DropdownMenuItem(value: 'PDS', child: Text('по периодам действия ставки')),
                      DropdownMenuItem(value: 'DNO', child: Text('на день наступления обязательств')),
                      DropdownMenuItem(value: 'KP', child: Text('на конец периода')),
                      DropdownMenuItem(value: 'DPIS', child: Text('на день подачи иска в суд (сегодня)')),
                      DropdownMenuItem(value: 'UD', child: Text('на указанную дату')),
                    ],
                    onChanged: (v) => setDialogState(() {
                      penaltyRateMode = v ?? 'JKU';
                      syncPresetFlag();
                    }),
                  ),
                  if (penaltyRateMode == 'UD') ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: penaltyRateDateCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Дата ставки (дд.мм.гггг)',
                        isDense: true,
                      ),
                    ),
                  ],
                  SwitchListTile.adaptive(
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('С 91-го дня считать по 1/130 (ч. 14 ст. 155 ЖК РФ)',
                        style: TextStyle(fontSize: 13)),
                    value: penaltyJkuProgressive,
                    onChanged: (v) => setDialogState(() {
                      penaltyJkuProgressive = v;
                      syncPresetFlag();
                    }),
                  ),
                  SwitchListTile.adaptive(
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('Первые 30 дней без пени (ч. 14 ст. 155 ЖК РФ)',
                        style: TextStyle(fontSize: 13)),
                    value: penaltyGrace,
                    onChanged: (v) => setDialogState(() {
                      penaltyGrace = v;
                      syncPresetFlag();
                    }),
                  ),
                  SwitchListTile.adaptive(
                    key: const ValueKey('court_order_cap_95_switch'),
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('Ограничить ставку ЦБ до 9,5% (ПП РФ № 474 / № 329)',
                        style: TextStyle(fontSize: 13)),
                    value: penaltyCap95,
                    onChanged: (v) => setDialogState(() {
                      penaltyCap95 = v;
                      syncPresetFlag();
                    }),
                  ),
                  SwitchListTile.adaptive(
                    key: const ValueKey('court_order_monthly_jku_switch'),
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('Помесячный расчёт пеней с учётом срока оплаты каждого месяца',
                        style: TextStyle(fontSize: 13)),
                    value: useMonthlyJkuPenalties,
                    onChanged: (v) => setDialogState(() {
                      useMonthlyJkuPenalties = v;
                      if (v) penaltyStartCtrl.clear();
                      syncPresetFlag();
                    }),
                  ),
                  SwitchListTile.adaptive(
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('Не начислять пени в периоды мораториев (ПП РФ № 424/2020, № 497/2022)',
                        style: TextStyle(fontSize: 13)),
                    value: penaltyMoratorium,
                    onChanged: (v) => setDialogState(() {
                      penaltyMoratorium = v;
                      syncPresetFlag();
                    }),
                  ),

                  const SizedBox(height: 8),
                  const Text('Частичная оплата задолженности',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  SwitchListTile.adaptive(
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('Брать из базы автоматически', style: TextStyle(fontSize: 13)),
                    subtitle: const Text('Оплаты из кассы и банковских реестров по каждому ЛС',
                        style: TextStyle(fontSize: 11.5)),
                    value: partialAuto,
                    onChanged: (v) => setDialogState(() => partialAuto = v),
                  ),
                  if (!partialAuto) ...[
                    const Text(
                      'Ручная оплата уменьшит долг одного лицевого счёта. Введите только платёж, который ещё не учтён в ведомости.',
                      style: TextStyle(fontSize: 12),
                    ),
                    Row(children: [
                      Expanded(
                        child: TextField(
                          controller: partialDateCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Дата оплаты',
                            hintText: 'дд.мм.гггг',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: partialAmountCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(
                            labelText: 'Сумма ₽',
                            isDense: true,
                          ),
                        ),
                      ),
                    ]),
                  ],

                  const SizedBox(height: 16),
                  const Text('Формат выгрузки', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  const SizedBox(height: 8),
                  IosSegmentedControl<String>(
                    segments: const {
                      'zip': 'ZIP (отдельные)',
                      'single': 'Один DOCX',
                    },
                    selected: outputFormat,
                    onChanged: (v) => setDialogState(() => outputFormat = v),
                  ),

                  const SizedBox(height: 16),
                  const Text('Фильтры', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  SwitchListTile.adaptive(
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('Исключить с обещаниями', style: TextStyle(fontSize: 13)),
                    value: excludePromises,
                    onChanged: (v) => setDialogState(() => excludePromises = v),
                  ),
                  SwitchListTile.adaptive(
                    dense: true, contentPadding: EdgeInsets.zero,
                    key: const ValueKey('court_order_exclude_payers'),
                    title: const Text('Исключить платящих', style: TextStyle(fontSize: 13)),
                    subtitle: const Text('Если оплата была минимум в двух из трёх последних месяцев, счёт будет исключён целиком.'),
                    value: excludePayers,
                    onChanged: (v) => setDialogState(() => excludePayers = v),
                  ),
                  SwitchListTile.adaptive(
                    key: const ValueKey('court_order_exclude_court_decisions'),
                    dense: true, contentPadding: EdgeInsets.zero,
                    title: const Text('Исключить с активным судебным решением', style: TextStyle(fontSize: 13)),
                    value: excludeCourtDecisions,
                    onChanged: (v) => setDialogState(() => excludeCourtDecisions = v),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: excludeFioCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Исключить ФИО (через запятую)',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
            FilledButton.icon(
              icon: const Icon(Icons.balance),
              label: const Text('Сформировать'),
              onPressed: () {
                final cleanTariff =
                    sanitizeExportField(tariffCtrl.text).replaceAll(',', '.');
                final cleanExcludeFio = sanitizeExportField(excludeFioCtrl.text);
                final cleanRateDate = sanitizeExportField(penaltyRateDateCtrl.text);
                final cleanPenaltyStart = sanitizeExportField(penaltyStartCtrl.text);
                final cleanPartialDate = sanitizeExportField(partialDateCtrl.text);
                final cleanPartialAmount =
                    sanitizeExportField(partialAmountCtrl.text).replaceAll(',', '.');
                _submitLegalExport(ctx, {
                  'org_name': sanitizeExportField(orgNameCtrl.text),
                  'director_title': sanitizeExportField(directorTitleCtrl.text),
                  'director_name': sanitizeExportField(directorNameCtrl.text),
                  'city': sanitizeExportField(cityCtrl.text),
                  'org_address': sanitizeExportField(orgAddressCtrl.text),
                  'org_inn': sanitizeExportField(orgInnCtrl.text),
                  'org_ogrn': sanitizeExportField(orgOgrnCtrl.text),
                  'court_name': sanitizeExportField(courtNameCtrl.text),
                  'court_address': sanitizeExportField(courtAddressCtrl.text),
                  'contract_date': sanitizeExportField(contractDateCtrl.text),
                  'tariff_per_sqm': cleanTariff.isNotEmpty ? cleanTariff : '0',
                  'period_from': sanitizeExportField(periodFromCtrl.text),
                  'period_to': sanitizeExportField(periodToCtrl.text),
                  'representative_name': sanitizeExportField(representativeCtrl.text),
                  'bank_name': sanitizeExportField(bankNameCtrl.text),
                  'bik': sanitizeExportField(bikCtrl.text),
                  'bank_account': sanitizeExportField(bankAccountCtrl.text),
                  'corr_account': sanitizeExportField(corrAccountCtrl.text),
                  'output_format': outputFormat,
                  'exclude_promises': excludePromises.toString(),
                  'exclude_payers': excludePayers.toString(),
                  'exclude_court_decisions': excludeCourtDecisions.toString(),
                  if (cleanExcludeFio.isNotEmpty)
                    'exclude_fio': cleanExcludeFio,
                  // Настройки расчёта пени
                  'penalty_fraction': penaltyFraction,
                  'penalty_rate_mode': penaltyRateMode,
                  if (penaltyRateMode == 'UD' && cleanRateDate.isNotEmpty)
                    'penalty_rate_date': cleanRateDate,
                  if (!useMonthlyJkuPenalties && cleanPenaltyStart.isNotEmpty)
                    'penalty_start': cleanPenaltyStart,
                  'penalty_grace_days': penaltyGrace ? '30' : '0',
                  'penalty_jku_progressive': penaltyJkuProgressive.toString(),
                  'penalty_cap_9_5': penaltyCap95.toString(),
                  'use_monthly_jku_penalties': useMonthlyJkuPenalties.toString(),
                  'penalty_moratorium': penaltyMoratorium.toString(),
                  'partial_payment_auto': partialAuto.toString(),
                  if (!partialAuto && cleanPartialDate.isNotEmpty)
                    'partial_payment_date': cleanPartialDate,
                  if (!partialAuto && cleanPartialAmount.isNotEmpty)
                    'partial_payment_amount': cleanPartialAmount,
                });
              },
            ),
          ],
        ),
      ),
    );
  }

  List<PopupMenuEntry<String>> _exportItems(BuildContext context) => [
      PopupMenuItem(value: 'excel', child: ListTile(leading: IosSquircleIcon(icon: Icons.table_chart_rounded, color: AppTheme.green(context), size: 28), title: const Text('Excel (.xlsx)'))),
      PopupMenuItem(value: 'pdf', child: ListTile(leading: IosSquircleIcon(icon: Icons.picture_as_pdf_rounded, color: AppTheme.red(context), size: 28), title: const Text('PDF таблица'))),
      const PopupMenuDivider(),
      PopupMenuItem(value: 'dosudebnoye', child: ListTile(leading: IosSquircleIcon(icon: Icons.gavel_rounded, color: AppTheme.orange(context), size: 28), title: const Text('Досудебное (личное)'))),
      PopupMenuItem(value: 'obshee-dosudebnoye', child: ListTile(leading: IosSquircleIcon(icon: Icons.list_alt_rounded, color: AppTheme.orange(context), size: 28), title: const Text('Досудебное (общее)'))),
      PopupMenuItem(value: 'court-order', child: ListTile(leading: IosSquircleIcon(icon: Icons.balance_rounded, color: AppTheme.systemIndigo, size: 28), title: const Text('Заявление на судебный приказ (DOCX)'))),
      const PopupMenuDivider(),
      PopupMenuItem(value: 'baosna-xml', child: ListTile(leading: IosSquircleIcon(icon: Icons.code_rounded, color: AppTheme.systemTeal, size: 28), title: const Text('БАОСНА (XML)'))),
      PopupMenuItem(value: 'baosna-json', child: ListTile(leading: IosSquircleIcon(icon: Icons.data_object_rounded, color: AppTheme.systemIndigo, size: 28), title: const Text('БАОСНА (JSON)'))),
      PopupMenuItem(value: 'baosna-xls', child: ListTile(leading: IosSquircleIcon(icon: Icons.grid_on_rounded, color: AppTheme.green(context), size: 28), title: const Text('БАОСНА (XLS)'))),
    ];

  void _openReconcile() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => const ReceiptReconcileScreen()),
  );

  void _openDiagnostics() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => const ReceiptDiagnosticsScreen()),
  );

  Future<void> _openOffBalance() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const OffBalanceScreen(initialTab: 'documents'),
      ),
    );
    if (mounted) _loadDocuments();
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canImportXls = perms.hasPermission(PermissionKey.dataImport) ||
        perms.hasPermission(PermissionKey.accountImport);
    final canExportGis = perms.hasPermission(PermissionKey.dataExport);
    final canReadReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileRead);
    final canScanReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileScan);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWideScreen = screenWidth >= 900;

    final showShortcuts = screenWidth >= 1200;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: screenWidth < 420 ? 4 : null,
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('Платежные документы'),
        ),
        actions: [
          if (isWideScreen) const CashierOutboxHeaderChip(),
          if ((canImportXls || canExportGis) && isWideScreen) ...[
            GisExchangeBar(
              canImport: canImportXls,
              canExport: canExportGis,
              isExporting: _isGisExporting,
              compact: true,
              importKey: const ValueKey('payment_docs_gis_import_btn'),
              exportKey: const ValueKey('payment_docs_gis_export_btn'),
              importTooltip: 'Загрузить платёжные документы (Импорт XLS)',
              exportTooltip: 'Выгрузить шаблон платёжных документов ГИС ЖКХ',
              onImport: _importPaymentDocsXls,
              onExport: _exportGisPaymentDocs,
            ),
            const SizedBox(width: 8),
          ],
          if ((canScanReconcile || canReadReconcile) && showShortcuts) ...[
            IosCircleIconButton(
              key: const Key('payment_docs_reconcile_btn'),
              icon: Icons.document_scanner_rounded,
              tooltip: 'Сверка по старым чекам',
              size: 34,
              iconSize: 18,
              onPressed: _openReconcile,
            ),
            const SizedBox(width: 6),
          ],
          if (canReadReconcile && showShortcuts) ...[
            IosCircleIconButton(
              key: const Key('payment_docs_diagnostics_btn'),
              icon: Icons.health_and_safety_outlined,
              tooltip: 'Диагностика аномалий базы',
              size: 34,
              iconSize: 18,
              onPressed: _openDiagnostics,
            ),
            const SizedBox(width: 6),
          ],
          if (perms.hasPermission(PermissionKey.accountCreate)) ...[
            IosCircleIconButton(
              icon: Icons.add_rounded,
              tooltip: 'Создать платёжный документ',
              size: 34,
              iconSize: 18,
              onPressed: _showCreateDocumentDialog,
            ),
            const SizedBox(width: 6),
          ],
          // Экспорт (+ живой счётчик скачанных байт при больших потоковых выгрузках)
          if (isWideScreen && _isExporting && _exportReceivedBytes > 0) ...[
            Center(
              child: IosStatusPill(
                label: formatDownloadProgress(_exportReceivedBytes),
                color: AppTheme.accent(context),
              ),
            ),
            const SizedBox(width: 6),
          ],
          if (isWideScreen) ...[
            IosCirclePopupMenuButton<String>(
              icon: Icons.upload_rounded,
              tooltip: 'Экспорт',
              size: 34,
              iconSize: 18,
              enabled: !_isExporting,
              isLoading: _isExporting,
              onSelected: _exportFile,
              itemBuilder: _exportItems,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Обновить',
              size: 34,
              iconSize: 18,
              onPressed: _loadDocuments,
            ),
            const SizedBox(width: 6),
          ],
          IosCirclePopupMenuButton<String>(
            icon: Icons.more_horiz_rounded,
            tooltip: 'Ещё',
            onSelected: _exportFile,
            itemBuilder: (ctx) => [
              if (canScanReconcile || canReadReconcile)
                PopupMenuItem(
                  key: const Key('payment_docs_reconcile_btn'),
                  onTap: _openReconcile,
                  child: const Text('Сверка по чекам'),
                ),
              if (canReadReconcile)
                PopupMenuItem(
                  key: const Key('payment_docs_diagnostics_btn'),
                  onTap: _openDiagnostics,
                  child: const Text('Диагностика'),
                ),
              PopupMenuItem(
                key: const Key('payment_docs_off_balance_btn'),
                onTap: _openOffBalance,
                child: const Text('Снятые с баланса'),
              ),
              PopupMenuItem(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const CashierHelpScreen()),
                ),
                child: const Text('Инструкция кассира'),
              ),
              if (!isWideScreen) ...[
                PopupMenuItem(
                  onTap: _loadDocuments,
                  child: const Text('Обновить'),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  enabled: false,
                  child: Text(_isExporting ? 'Идёт экспорт…' : 'Экспорт'),
                ),
                if (!_isExporting) ..._exportItems(ctx),
              ],
            ],
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: LayoutBuilder(builder: (context, constraints) {
        final isWide = constraints.maxWidth > 900;
        final horizontalPad = AppTheme.pageHorizontalPadding(constraints.maxWidth);

        // В низком окне фильтры и сводка прокручиваются вместе с документами.
        final scrollHeader = constraints.maxHeight < 500 || constraints.maxWidth < 480;
        final header = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isWideScreen && _isExporting && _exportReceivedBytes > 0)
              Center(
                child: IosStatusPill(
                  label: formatDownloadProgress(_exportReceivedBytes),
                  color: AppTheme.accent(context),
                ),
              ),
            // ═══ Плашка актуальности кэша и промежуточный итог офлайн-смены ═══
            if (_servedFromCache)
              Padding(
                padding: EdgeInsets.fromLTRB(horizontalPad, 8, horizontalPad, 0),
                child: OfflineFreshnessBadge(
                  cachedAt: _cachedAt,
                  onRefresh: _loadDocuments,
                ),
              ),
            Builder(builder: (ctx) {
              final outbox = ref.watch(outboxSummaryProvider).value ?? const OutboxSummary();
              if (outbox.isEmpty) return const SizedBox.shrink();
              final color = outbox.hasProblems ? AppTheme.red(ctx) : AppTheme.orange(ctx);
              final sumNote = outbox.pendingAmount > 0
                  ? ' (с учётом ${formatRub(outbox.pendingAmount)} в очереди отправки)'
                  : '';
              return Padding(
                padding: EdgeInsets.fromLTRB(horizontalPad, 8, horizontalPad, 0),
                child: InkWell(
                  onTap: () => showSyncCenterSheet(ctx),
                  borderRadius: BorderRadius.circular(14),
                  child: IosGlassCard(
                    tintColor: color,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    child: Row(
                      children: [
                        Icon(
                          outbox.hasProblems
                              ? Icons.sync_problem_rounded
                              : Icons.schedule_rounded,
                          size: 16,
                          color: color,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            outbox.hasProblems
                                ? 'Итог смены: ошибок ${outbox.failedNeedsReview}, в очереди ${outbox.unsynced}$sumNote'
                                : 'Промежуточный итог смены: ${outbox.unsynced} оп.$sumNote',
                            key: const Key('shift_outbox_summary_text'),
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Theme.of(ctx).colorScheme.onSurface,
                            ),
                          ),
                        ),
                        Text(
                          'Открыть',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),

            // ═══ Поиск ═══
            Padding(
              padding: EdgeInsets.fromLTRB(horizontalPad, 6, horizontalPad, 4),
              child: IosSearchBar(
                controller: _searchController,
                hintText: 'ФИО, ЛС или адрес',
                height: isWide ? 42 : 40,
                onChanged: (_) {
                  setState(() {});
                  _onSearchChanged();
                },
                onClear: _loadDocuments,
              ),
            ),

            // ═══ Фильтры ═══
            _buildFilterChips(horizontalPad),

            // ═══ Статистика ═══
            if (_stats.isNotEmpty) _buildStatsBar(isWide, horizontalPad),

            // ═══ Сводка, ГИС-обмен (mobile) и сортировка ═══
            _buildSortBar(
              horizontalPad,
              showMobileGisBar: !isWideScreen && (canImportXls || canExportGis),
              canImportXls: canImportXls,
              canExportGis: canExportGis,
            ),
          ],
        );
        final status = _isLoading
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null
                ? (_isNetworkError
                    ? OfflineEmptyStateCard(
                        message: _error,
                        onRetry: _loadDocuments,
                      )
                    : IosEmptyState(
                        icon: Icons.error_outline_rounded,
                        iconColor: AppTheme.red(context),
                        title: 'Не удалось загрузить документы',
                        subtitle: _error!,
                        action: FilledButton.icon(
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Повторить'),
                          onPressed: _loadDocuments,
                        ),
                      ))
                : _documents.isEmpty
                    ? IosEmptyState(
                        icon: Icons.search_off_rounded,
                        iconColor: AppTheme.accent(context),
                        title: 'Документы не найдены',
                        subtitle: 'Попробуйте изменить поисковый запрос или фильтры',
                        action: _hasActiveFilters()
                            ? OutlinedButton.icon(
                                onPressed: _clearFilters,
                                icon: const Icon(Icons.clear_all_rounded, size: 18),
                                label: const Text('Сбросить фильтры'),
                              )
                            : null,
                      )
                    : null;
        final headerCount = scrollHeader ? 1 : 0;
        final list = Scrollbar(
          controller: _listScrollController,
          thumbVisibility: isWide,
          interactive: true,
          child: ListView.separated(
            key: const Key('payment_docs_list'),
            controller: _listScrollController,
            padding: const EdgeInsets.only(top: 4, bottom: 24),
            itemCount: headerCount + (status == null ? _documents.length + 1 : 1),
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              if (index < headerCount) return header;
              if (status != null) return status;
              final i = index - headerCount;
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                child: i < _documents.length
                    ? _buildDocumentCard(_documents[i], isWide)
                    : _buildPaginationFooter(isWide),
              );
            },
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!scrollHeader) header,
            Expanded(
              child: RefreshIndicator(
                onRefresh: _loadDocuments,
                notificationPredicate: (notice) =>
                    status == null && defaultScrollNotificationPredicate(notice),
                child: list,
              ),
            ),
          ],
        );
      }),
    );
  }

  Widget _buildPaginationFooter(bool isWide) {
    final cs = Theme.of(context).colorScheme;
    if (_isLoadingMore) {
      return Padding(
        key: const Key('pd_pagination_loading'),
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            Text(
              'Загрузка документов (${_documents.length} из $_totalCount)...',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(155)),
            ),
          ],
        ),
      );
    }

    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: IosGlassCard(
          tintColor: AppTheme.red(context),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: AppTheme.red(context)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Не удалось загрузить следующую страницу: $_loadMoreError',
                  style: TextStyle(fontSize: 12.5, color: cs.onSurface),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('pd_pagination_retry_btn'),
                onPressed: _loadMoreDocuments,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }

    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          children: [
            Text(
              'Показано ${_documents.length} из $_totalCount',
              style: TextStyle(
                fontSize: 12.5,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: cs.onSurface.withAlpha(145),
              ),
            ),
            FilledButton.tonalIcon(
              key: const Key('pd_pagination_load_more_btn'),
              onPressed: _loadMoreDocuments,
              icon: const Icon(Icons.expand_more_rounded, size: 18),
              label: const Text('Загрузить ещё'),
            ),
          ],
        ),
      );
    }

    return Padding(
      key: const Key('pd_pagination_end'),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        children: [
          Text(
            'Показаны все ${_documents.length} док.',
            style: TextStyle(
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: cs.onSurface.withAlpha(125),
            ),
          ),
          if (_showScrollToTop) ...[
            TextButton.icon(
              key: const Key('pd_pagination_scroll_top_btn'),
              onPressed: _scrollToTop,
              icon: const Icon(Icons.arrow_upward_rounded, size: 16),
              label: const Text('Наверх'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFilterChips(double horizontalPad) {
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.trackpad,
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
        },
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: horizontalPad, vertical: 4),
        child: Row(
        children: [
          _buildFilterChip(
            label: _selectedPeriod != null ? _formatPeriod(_selectedPeriod!) : 'Период',
            icon: Icons.calendar_month_rounded,
            isSelected: _selectedPeriod != null,
            onTap: _showPeriodPicker,
          ),
          const SizedBox(width: 6),
          _buildFilterChip(
            label: _selectedLocationName ?? 'Дом',
            icon: Icons.home_rounded,
            isSelected: _selectedLocationId != null,
            onTap: _showLocationPicker,
          ),
          const SizedBox(width: 6),
          FilterChip(
            label: const Text('Должники'),
            avatar: Icon(Icons.warning_amber_rounded, size: 16, color: _hasDebt ? red : null),
            selected: _hasDebt,
            onSelected: (v) { setState(() { _hasDebt = v; _hasOverpayment = false; }); _loadDocuments(); },
            selectedColor: red.withAlpha(45),
          ),
          const SizedBox(width: 6),
          FilterChip(
            label: const Text('Переплата'),
            avatar: Icon(Icons.check_circle_outline_rounded, size: 16, color: _hasOverpayment ? green : null),
            selected: _hasOverpayment,
            onSelected: (v) { setState(() { _hasOverpayment = v; _hasDebt = false; }); _loadDocuments(); },
            selectedColor: green.withAlpha(45),
          ),
          const SizedBox(width: 6),
          FilterChip(
            key: const ValueKey('pd_filter_court_decision'),
            label: const Text('Судебное решение'),
            avatar: Icon(Icons.gavel_rounded, size: 16, color: _hasCourtDecision ? red : null),
            selected: _hasCourtDecision,
            onSelected: (v) { setState(() => _hasCourtDecision = v); _loadDocuments(); },
            selectedColor: red.withAlpha(45),
          ),
          const SizedBox(width: 6),
          _buildFilterChip(
            label: _minDebt != null || _maxDebt != null
                ? '${_minDebt?.toStringAsFixed(0) ?? '0'} - ${_maxDebt?.toStringAsFixed(0) ?? '∞'} ₽'
                : 'Сумма долга',
            icon: Icons.currency_ruble_rounded,
            isSelected: _minDebt != null || _maxDebt != null,
            onTap: _showDebtRangePicker,
          ),
          if (_hasActiveFilters()) ...[
            const SizedBox(width: 8),
            ActionChip(
              label: const Text('Сбросить'),
              avatar: const Icon(Icons.clear_all_rounded, size: 16),
              onPressed: _clearFilters,
            ),
          ],
        ],
      ),
      ),
    );
  }

  Widget _buildFilterChip({required String label, required IconData icon, required bool isSelected, required VoidCallback onTap}) {
    final accent = AppTheme.accent(context);
    return ActionChip(
      onPressed: onTap,
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
          color: isSelected ? Colors.white : null,
        ),
      ),
      avatar: Icon(icon, size: 16, color: isSelected ? Colors.white : accent),
      backgroundColor: isSelected ? accent : null,
      side: isSelected ? BorderSide(color: accent) : null,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  Widget _buildStatsBar([bool isWide = false, double horizontalPad = 12]) {
    final debtorsCount = _stats['debtors_count'] ?? 0;
    final totalDebt = (_stats['total_debt'] as num?)?.toDouble() ?? 0;
    final totalCharged = (_stats['total_charged'] as num?)?.toDouble() ?? 0;
    final totalPaid = (_stats['total_paid'] as num?)?.toDouble() ?? 0;

    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    if (isWide) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPad, vertical: 6),
        child: Row(children: [
          Expanded(child: _statCard('Начислено', totalCharged, orange, Icons.receipt_long_rounded)),
          const SizedBox(width: 10),
          Expanded(child: _statCard('Оплачено', totalPaid, green, Icons.payments_rounded)),
          const SizedBox(width: 10),
          Expanded(child: _statCard('Общий долг', totalDebt, totalDebt > 0 ? red : green, Icons.account_balance_wallet_rounded)),
          const SizedBox(width: 10),
          Expanded(child: _statCard('Должников', debtorsCount.toDouble(), red, Icons.people_rounded, isCount: true)),
        ]),
      );
    }

    return IosGlassCard(
      margin: EdgeInsets.symmetric(horizontal: horizontalPad, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: LayoutBuilder(builder: (context, constraints) {
        final items = [
          _buildStatItem('Начисл.', totalCharged, orange),
          _buildStatItem('Оплач.', totalPaid, green),
          _buildStatItem('Долг', totalDebt, totalDebt > 0 ? red : green),
          _buildStatItem('Должн.', debtorsCount.toDouble(), red, isCount: true),
        ];
        if (constraints.maxWidth >= 600) return Row(children: items);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: items.sublist(0, 2)),
            const SizedBox(height: 8),
            Row(children: items.sublist(2)),
          ],
        );
      }),
    );
  }

  Widget _statCard(String label, double value, Color color, IconData icon, {bool isCount = false}) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      tintColor: color,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        IosSquircleIcon(icon: icon, color: color, size: 36),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(140))),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              isCount ? '${value.toInt()}' : formatRub(value),
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: color),
            ),
          ),
        ])),
      ]),
    );
  }

  Widget _buildStatItem(String label, double value, Color color, {bool isCount = false}) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: TextStyle(fontSize: 10.5, color: cs.onSurface.withAlpha(135))),
              const SizedBox(height: 2),
              Text(
                isCount ? '${value.toInt()}' : formatRub(value),
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSortBar(
    double horizontalPad, {
    required bool showMobileGisBar,
    required bool canImportXls,
    required bool canExportGis,
  }) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final sortLabels = {
      'last_payment': 'Последние оплаты',
      'debt_end': 'Долг',
      'total_charged': 'Начислено',
      'total_paid': 'Оплачено',
      'period': 'Период',
      'fio': 'ФИО',
      'account_number': 'Л/С',
      'address': 'Адрес',
    };

    final paged = _documents.isNotEmpty && _documents.length < _totalCount;
    final separateCount = MediaQuery.sizeOf(context).width < 520 &&
        (paged || _totalCount >= 10000);
    final countLabel = paged
        ? 'Показано ${_documents.length} из $_totalCount док.'
        : '$_totalCount док.';
    final countText = Text(
      countLabel,
      key: const ValueKey('payment_docs_count_text'),
      maxLines: separateCount ? null : 1,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: cs.onSurface.withAlpha(145),
      ),
    );

    final sortControls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.sort_rounded, size: 17, color: accent),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border.all(
              color: AppTheme.glassBorder(context),
              width: AppTheme.cardBorderWidth,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: DropdownButton<String>(
            key: const ValueKey('payment_docs_sort_dropdown'),
            value: _sortBy,
            underline: const SizedBox.shrink(),
            isDense: true,
            style: TextStyle(
              fontSize: 13,
              color: cs.onSurface,
              fontWeight: FontWeight.w500,
            ),
            items: sortLabels.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged: (v) {
              if (v != null && v != _sortBy) {
                setState(() {
                  _sortBy = v;
                  _sortOrder = defaultPaymentDocumentsSortOrder(v);
                });
                _loadDocuments();
              }
            },
          ),
        ),
        const SizedBox(width: 6),
        IosCircleIconButton(
          key: const ValueKey('payment_docs_sort_order_btn'),
          icon: _sortOrder == 'desc'
              ? Icons.arrow_downward_rounded
              : Icons.arrow_upward_rounded,
          tooltip: _sortOrder == 'desc' ? 'По убыванию' : 'По возрастанию',
          iconColor: accent,
          size: 32,
          iconSize: 17,
          onPressed: () {
            setState(() => _sortOrder = _sortOrder == 'desc' ? 'asc' : 'desc');
            _loadDocuments();
          },
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPad, 4, horizontalPad, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (separateCount) countText,
          if (showMobileGisBar) ...[
            Row(
              children: [
                if (!separateCount) countText,
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: GisExchangeBar(
                        canImport: canImportXls,
                        canExport: canExportGis,
                        isExporting: _isGisExporting,
                        compact: false,
                        importKey: const ValueKey('payment_docs_gis_import_btn'),
                        exportKey: const ValueKey('payment_docs_gis_export_btn'),
                        importTooltip: 'Загрузить платёжные документы (Импорт XLS)',
                        exportTooltip: 'Выгрузить шаблон платёжных документов ГИС ЖКХ',
                        onImport: _importPaymentDocsXls,
                        onExport: _exportGisPaymentDocs,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  'Сортировка',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface.withAlpha(125),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: sortControls,
                    ),
                  ),
                ),
              ],
            ),
          ] else
            Row(
              children: [
                if (!separateCount) countText,
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: sortControls,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildDocumentCard(Map<String, dynamic> doc, [bool isWide = false]) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final docId = doc['id'] as int?;
    final outboxItems = ref.watch(outboxActiveItemsProvider).value ?? const [];
    var pendingDocPaid = 0.0;
    var pendingDocCharged = 0.0;
    var pendingDocRecalc = 0.0;
    var pendingOpsCount = 0;
    if (docId != null) {
      for (final op in outboxItems) {
        if (op.docId != docId) continue;
        pendingOpsCount++;
        if (op.operationType == OutboxOperationType.cashierPayment ||
            op.operationType == OutboxOperationType.cashierPayAuto) {
          pendingDocPaid += (op.amount ?? 0.0);
        } else if (op.operationType == OutboxOperationType.cashierCharge) {
          pendingDocCharged += (op.amount ?? 0.0);
        } else if (op.operationType == OutboxOperationType.cashierRecalc) {
          pendingDocRecalc += (op.amount ?? 0.0);
        }
      }
    }
    final rawDebtEnd = (doc['total_debt_end'] as num?)?.toDouble() ?? 0.0;
    final rawPaid = (doc['total_paid'] as num?)?.toDouble() ?? 0.0;
    final rawCharged = (doc['total_charged'] as num?)?.toDouble() ?? 0.0;
    final rawRecalc = (doc['total_recalc'] as num?)?.toDouble() ?? 0.0;
    final totalDebtEnd = rawDebtEnd - pendingDocPaid + pendingDocCharged + pendingDocRecalc;
    final effectivePaid = rawPaid + pendingDocPaid;
    final effectiveCharged = rawCharged + pendingDocCharged;
    final effectiveRecalc = rawRecalc + pendingDocRecalc;
    final isDebt = totalDebtEnd > 0.01;
    final isOverpaid = totalDebtEnd < -0.01;
    final debtColor = isDebt ? red : isOverpaid ? green : cs.onSurface.withAlpha(135);
    final docAccountId = (doc['account_id'] as num?)?.toInt();
    final legalCase = LegalCaseSummary.tryFromDynamic(doc['legal_case']);
    final hasCourtDecision = doc['has_court_decision'] == true;
    final hasActiveCourtDecision =
        (legalCase?.isActiveCourtDecision ?? false) ||
        (legalCase == null && hasCourtDecision);
    final hasVisibleLegalBadge =
        hasActiveCourtDecision ||
        (legalCase != null && legalCase.isInWork);
    final canReadLegal = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.legalCaseRead);
    final lastPayDateFormatted =
        formatLastPaymentDateRu(doc['last_payment_date']?.toString());

    final stackDetails = MediaQuery.sizeOf(context).width < 500;
    final address = (doc['address'] ?? doc['location_name'] ?? '').toString();
    final apartment = stackDetails
        ? RegExp(r'(?:^|[,\s]+)кв(?:артира)?\.?\s*№?\s*(\d[^,]*)$', caseSensitive: false)
            .firstMatch(address)
        : null;
    final apartmentNumber = apartment?.group(1) ?? doc['apartment']?.toString();
    final debt = IosStatusPill(
      label: formatRub(totalDebtEnd),
      color: debtColor,
    );
    final period = Text(
      _formatPeriod(doc['period_date'] ?? ''),
      style: TextStyle(fontSize: 11, color: accent, fontWeight: FontWeight.w600),
    );
    final addressStyle = TextStyle(
      fontSize: isWide ? 12.5 : 11.5,
      color: cs.onSurface.withAlpha(145),
    );

    return IosGlassCard(
      onTap: () async {
        await Navigator.push(context, MaterialPageRoute(
          builder: (_) => CashierDetailScreen(docId: doc['id']),
        ));
        if (mounted) {
          _loadDocuments(preserveScroll: true);
        }
      },
      padding: EdgeInsets.all(isWide ? 15 : 12),
      child: Row(
        children: [
          Container(
            width: 3.5,
            height: isWide ? 56 : 46,
            decoration: BoxDecoration(
              color: debtColor.withAlpha(isDebt || isOverpaid ? 220 : 90),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          SizedBox(width: isWide ? 14 : 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  doc['fio'] ?? 'Без имени',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: isWide ? 15 : 14, color: cs.onSurface),
                  overflow: stackDetails ? TextOverflow.visible : TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                if (stackDetails) ...[
                  Text(
                    [
                      'ЛС ${doc['account_number'] ?? '-'}',
                      if (apartmentNumber != null && apartmentNumber.isNotEmpty)
                        'кв. $apartmentNumber',
                    ].join(' · '),
                    style: addressStyle.copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (address.isNotEmpty)
                    Text(
                      apartment == null ? address : address.substring(0, apartment.start),
                      style: addressStyle,
                    ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [FittedBox(fit: BoxFit.scaleDown, child: debt), period],
                  ),
                ] else
                  Text(
                    '${doc['account_number'] ?? '-'} · $address',
                    style: addressStyle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    _miniTag('Начисл.', effectiveCharged, orange),
                    _miniTag('Оплач.', effectivePaid, green),
                    if (lastPayDateFormatted != null)
                      _sortBy == 'last_payment'
                          ? IosStatusPill(
                              label: 'Опл. $lastPayDateFormatted',
                              color: green,
                              showDot: true,
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.schedule_rounded,
                                  size: 12,
                                  color: green.withAlpha(200),
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  'Опл. $lastPayDateFormatted',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: green,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                    if (pendingDocPaid > 0.001)
                      Text(
                        'в очереди: ${formatRub(pendingDocPaid)}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: orange,
                        ),
                      )
                    else if (pendingOpsCount > 0)
                      Text(
                        'в очереди: $pendingOpsCount оп.',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: orange,
                        ),
                      ),
                    if (isWide) ...[
                      _miniTag('Д.нач', doc['total_debt_start'], cs.onSurface.withAlpha(140)),
                      _miniTag('Перер.', effectiveRecalc, accent),
                    ],
                    if (hasVisibleLegalBadge)
                      LegalCaseStatusBadge(
                        legalCase: legalCase,
                        hasCourtDecisionFallback: hasCourtDecision,
                        compact: true,
                        onTap: canReadLegal && docAccountId != null
                            ? () => _openLegalCaseSheetForDoc(doc)
                            : null,
                      ),
                    if (doc['dossier_unverified_warning'] == true)
                      IosStatusPill(
                        label: 'Анкета не проверена',
                        color: orange,
                        showDot: true,
                      )
                    else if (doc['dossier_review_status'] == 'verified')
                      IosStatusPill(
                        label: 'Досье ✓',
                        color: green,
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (!stackDetails) ...[
            SizedBox(width: isWide ? 14 : 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [debt, const SizedBox(height: 6), period],
            ),
          ],
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, size: 18, color: cs.onSurface.withAlpha(80)),
        ],
      ),
    );
  }

  Widget _miniTag(String label, dynamic value, Color color) {
    final val = (value as num?)?.toDouble() ?? 0;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 6, height: 6, decoration: BoxDecoration(color: color.withAlpha(170), shape: BoxShape.circle)),
      const SizedBox(width: 4),
      Flexible(child: Text('$label: ${formatRub(val)}', style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w500))),
    ]);
  }


  // ═══════ Пикеры для фильтров ═══════

  void _showPeriodPicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        final accent = AppTheme.accent(ctx);
        return Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.65),
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IosSheetHeader(
                  title: 'Период',
                  icon: Icons.calendar_month_rounded,
                  iconColor: accent,
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                    children: [
                      IosGlassCard(
                        tintColor: _selectedPeriod == null ? accent : null,
                        margin: const EdgeInsets.only(bottom: 6),
                        onTap: () { setState(() => _selectedPeriod = null); Navigator.pop(ctx); _loadDocuments(); },
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Row(
                          children: [
                            const Expanded(child: Text('Все периоды', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
                            if (_selectedPeriod == null) Icon(Icons.check_circle_rounded, color: accent, size: 20),
                          ],
                        ),
                      ),
                      ..._periods.map((p) {
                        final selected = _selectedPeriod == p;
                        return IosGlassCard(
                          tintColor: selected ? accent : null,
                          margin: const EdgeInsets.only(bottom: 6),
                          onTap: () { setState(() => _selectedPeriod = p); Navigator.pop(ctx); _loadDocuments(); },
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(
                            children: [
                              Expanded(child: Text(_formatPeriod(p), style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w600 : FontWeight.w400))),
                              if (selected) Icon(Icons.check_circle_rounded, color: accent, size: 20),
                            ],
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showLocationPicker() {
    final searchCtrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        var filtered = List<Map<String, dynamic>>.from(_locations);
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final accent = AppTheme.accent(ctx);
            final cs = Theme.of(ctx).colorScheme;
            return Container(
              height: MediaQuery.of(ctx).size.height * 0.72,
              decoration: BoxDecoration(
                color: Theme.of(ctx).scaffoldBackgroundColor,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(AppTheme.sheetCornerRadius)),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  children: [
                    IosSheetHeader(
                      title: 'Выбор дома',
                      subtitle: '${filtered.length} домов',
                      icon: Icons.apartment_rounded,
                      iconColor: accent,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                      child: IosSearchBar(
                        controller: searchCtrl,
                        hintText: 'Поиск дома...',
                        onChanged: (q) {
                          setSheetState(() {
                            final lower = q.toLowerCase();
                            filtered = _locations.where((l) => (l['name'] ?? '').toString().toLowerCase().contains(lower)).toList();
                          });
                        },
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
                        children: [
                          IosGlassCard(
                            tintColor: _selectedLocationId == null ? accent : null,
                            margin: const EdgeInsets.only(bottom: 6),
                            onTap: () { setState(() { _selectedLocationId = null; _selectedLocationName = null; }); Navigator.pop(ctx); _loadDocuments(); },
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            child: Row(
                              children: [
                                const Expanded(child: Text('Все дома', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
                                if (_selectedLocationId == null) Icon(Icons.check_circle_rounded, color: accent, size: 20),
                              ],
                            ),
                          ),
                          ...filtered.map((l) {
                            final selected = _selectedLocationId == l['id'];
                            return IosGlassCard(
                              tintColor: selected ? accent : null,
                              margin: const EdgeInsets.only(bottom: 6),
                              onTap: () { setState(() { _selectedLocationId = l['id']; _selectedLocationName = l['name']; }); Navigator.pop(ctx); _loadDocuments(); },
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(l['name'] ?? '', style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w600 : FontWeight.w500)),
                                        Text('${l['docs_count'] ?? 0} документов', style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(135))),
                                      ],
                                    ),
                                  ),
                                  if (selected) Icon(Icons.check_circle_rounded, color: accent, size: 20),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showDebtRangePicker() {
    final minC = TextEditingController(text: _minDebt?.toStringAsFixed(0) ?? '');
    final maxC = TextEditingController(text: _maxDebt?.toStringAsFixed(0) ?? '');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Диапазон долга'),
        content: Row(
          children: [
            Expanded(child: TextField(controller: minC, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'От (₽)'))),
            const SizedBox(width: 16),
            Expanded(child: TextField(controller: maxC, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'До (₽)'))),
          ],
        ),
        actions: [
          TextButton(onPressed: () { setState(() { _minDebt = null; _maxDebt = null; }); Navigator.pop(ctx); _loadDocuments(); }, child: const Text('Сбросить')),
          FilledButton(onPressed: () {
            setState(() {
              _minDebt = double.tryParse(minC.text);
              _maxDebt = double.tryParse(maxC.text);
            });
            Navigator.pop(ctx);
            _loadDocuments();
          }, child: const Text('Применить')),
        ],
      ),
    );
  }

  bool _hasActiveFilters() {
    return _selectedPeriod != null || _selectedLocationId != null || _hasDebt || _hasOverpayment || _hasCourtDecision || _minDebt != null || _maxDebt != null || _searchController.text.isNotEmpty;
  }

  void _clearFilters() {
    setState(() {
      _searchController.clear();
      _selectedPeriod = null;
      _selectedLocationId = null;
      _selectedLocationName = null;
      _hasDebt = false;
      _hasOverpayment = false;
      _hasCourtDecision = false;
      _minDebt = null;
      _maxDebt = null;
      _sortBy = 'address';
      _sortOrder = 'asc';
    });
    _loadDocuments();
  }

  // ═══════ Детали документа ═══════






  // ═══════ Утилиты ═══════

  String _formatPeriod(String dateStr) {
    if (dateStr.isEmpty) return '';
    try {
      final date = DateTime.parse(dateStr);
      const months = ['', 'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь', 'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь'];
      return '${months[date.month]} ${date.year}';
    } catch (e) {
      return dateStr;
    }
  }

  // ═══════ Создание документа вручную (POST /payment-documents/) ═══════

  Future<void> _showCreateDocumentDialog() async {
    final dio = ref.read(dioProvider);
    int? selectedLocId = _selectedLocationId;
    int? selectedAccountId = widget.accountId;
    List<Map<String, dynamic>> accounts = [];
    bool loadingAccounts = false;
    bool saving = false;

    final now = DateTime.now();
    DateTime periodDate;
    if (_selectedPeriod != null && _selectedPeriod!.length >= 7) {
      periodDate = DateTime.tryParse(_selectedPeriod!) ?? DateTime(now.year, now.month, 1);
    } else {
      periodDate = DateTime(now.year, now.month, 1);
    }

    // Если список домов для фильтра пустой (нет ПД), подгрузим справочник домов.
    List<Map<String, dynamic>> houses = List<Map<String, dynamic>>.from(_locations);
    if (houses.isEmpty) {
      try {
        final rows = await readDirectoryRows(
          dio,
          '/locations/',
          isCurrent: () => mounted,
        );
        houses = rows
            .map((e) => {'id': e['id'], 'name': e['name'] ?? e['address'] ?? 'Дом #${e['id']}'})
            .toList();
      } catch (_) {}
    }

    if (!mounted) return;

    var initialLoad = selectedLocId != null && widget.accountId == null;
    var accountRequest = 0;
    Future<void> loadHouseAccounts(BuildContext ctx, int locId, StateSetter setDlg) async {
      if (!ctx.mounted) return;
      final request = ++accountRequest;
      setDlg(() {
        loadingAccounts = true;
        accounts = [];
        selectedAccountId = null;
      });
      try {
        final r = await dio.get('/accounts/', queryParameters: {'location_id': locId, 'limit': 1000});
        if (!ctx.mounted || request != accountRequest) return;
        final list = (r.data is List ? r.data as List : const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        setDlg(() {
          accounts = list;
          loadingAccounts = false;
        });
      } catch (_) {
        if (!ctx.mounted || request != accountRequest) return;
        setDlg(() => loadingAccounts = false);
      }
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          if (initialLoad) {
            initialLoad = false;
            Future.microtask(() {
              if (ctx.mounted) loadHouseAccounts(ctx, selectedLocId!, setDlg);
            });
          }
          final periodStr = '${periodDate.year}-${periodDate.month.toString().padLeft(2, '0')}-01';
          return PopScope(
            canPop: !saving,
            child: AlertDialog(
            title: const Text('Новый платёжный документ'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.accountId != null)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('ЛС ${widget.accountNumber ?? "#${widget.accountId}"}'),
                        subtitle: widget.fio == null ? null : Text(widget.fio!),
                      )
                    else ...[
                      DropdownButtonFormField<int>(
                        initialValue: selectedLocId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Дом',
                          isDense: true,
                        ),
                        items: houses
                            .map((h) => DropdownMenuItem<int>(
                                  value: h['id'] as int,
                                  child: Text(h['name']?.toString() ?? '', overflow: TextOverflow.ellipsis),
                                ))
                            .toList(),
                        onChanged: saving ? null : (v) {
                          if (v != null) {
                            setDlg(() => selectedLocId = v);
                            loadHouseAccounts(ctx, v, setDlg);
                          }
                        },
                      ),
                      const SizedBox(height: 12),
                      if (loadingAccounts)
                        const Padding(
                          padding: EdgeInsets.all(8),
                          child: LinearProgressIndicator(),
                        )
                      else
                        DropdownButtonFormField<int>(
                          initialValue: selectedAccountId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Лицевой счёт',
                            isDense: true,
                          ),
                          items: accounts.map((a) {
                            final numStr = a['account_number']?.toString() ?? '#${a['id']}';
                            final fio = a['fio']?.toString() ?? '';
                            return DropdownMenuItem<int>(
                              value: a['id'] as int,
                              child: Text(
                                fio.isNotEmpty ? '$numStr — $fio' : numStr,
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          }).toList(),
                          onChanged: saving ? null : (v) => setDlg(() => selectedAccountId = v),
                        ),
                      const SizedBox(height: 12),
                    ],
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: IosSquircleIcon(icon: Icons.calendar_month_rounded, color: AppTheme.systemIndigo, size: 30),
                      title: const Text('Период'),
                      subtitle: Text(_formatPeriod(periodStr)),
                      trailing: const Icon(Icons.edit_calendar_rounded),
                      onTap: saving ? null : () async {
                        final picked = await showMonthYearPickerDialog(
                          context: ctx,
                          initialDate: periodDate,
                          firstYear: 2000,
                          lastYear: 2035,
                          title: 'Расчётный период',
                        );
                        if (picked != null && ctx.mounted) {
                          setDlg(() => periodDate = DateTime(picked.year, picked.month, 1));
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
              FilledButton.icon(
                onPressed: (saving || selectedAccountId == null || loadingAccounts)
                    ? null
                    : () async {
                        if (saving || selectedAccountId == null || loadingAccounts) return;
                        if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.accountCreate) ||
                            !identical(dio, ref.read(dioProvider))) {
                          Navigator.pop(ctx);
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                            content: Text('Доступ изменился. Документ не создан.'),
                          ));
                          return;
                        }
                        setDlg(() => saving = true);
                        final payload = <String, dynamic>{
                          'account_id': selectedAccountId,
                          'period_date': periodStr,
                        };
                        Future<void> enqueueOfflineCreate() async {
                          final scope = ref.read(outboxActorScopeProvider);
                          var userId = scope.userId;
                          if (userId <= 0) {
                            userId = (await UserCacheService.getCachedUser())?.id ?? 0;
                          }
                          await ref.read(offlineOutboxRepositoryProvider).enqueue(
                                organizationId: scope.organizationId,
                                userId: userId,
                                operationType: OutboxOperationType.cashierCreateDocument,
                                title: 'Новый ПД · $periodStr (ЛС #$selectedAccountId)',
                                endpoint: '/payment-documents/',
                                payload: payload,
                              );
                        }
                        try {
                          int? createdId;
                          final outcome = await offlineAwareWrite(
                            isOffline: ref.read(isOfflineProvider),
                            canEditOffline: ref.read(canEditOfflineProvider),
                            online: () async {
                              final resp = await dio.post(
                                '/payment-documents/',
                                data: payload,
                              );
                              final created = resp.data is Map
                                  ? Map<String, dynamic>.from(resp.data as Map)
                                  : null;
                              createdId = (created?['id'] as num?)?.toInt();
                            },
                            offline: enqueueOfflineCreate,
                          );
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (!mounted) return;
                          if (outcome == WriteOutcome.queued) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: const Text(
                                  'Создание документа сохранено в очередь отправки. Он появится после синхронизации.',
                                ),
                                backgroundColor: AppTheme.orange(context),
                              ),
                            );
                            return;
                          }
                          _loadDocuments();
                          if (createdId != null) {
                            await Navigator.push(
                              context,
                              MaterialPageRoute(builder: (_) => CashierDetailScreen(docId: createdId!)),
                            );
                            if (mounted) _loadDocuments();
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            setDlg(() => saving = false);
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(
                                content: Text(ErrorMessageMapper.map(e)),
                                backgroundColor: AppTheme.red(ctx),
                              ),
                            );
                          }
                        }
                      },
                icon: saving
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.add, size: 18),
                label: const Text('Создать'),
              ),
            ],
            ),
          );
        },
      ),
    );
  }
}


