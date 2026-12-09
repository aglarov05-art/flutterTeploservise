import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/permission_key.dart';
import '../models/whatsapp_broadcast_models.dart';
import '../services/permission_service.dart';
import '../services/whatsapp_broadcast_service.dart';
import '../utils/app_theme.dart';
import '../utils/money_format.dart';
import '../utils/network_errors.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/account_phone_dialog.dart';
import '../widgets/ios_ui.dart';

const Color _kWaGreen = Color(0xFF25D366);
const Color _kWaDarkGreen = Color(0xFF128C7E);

String _formatWaNetworkError(Object error, {required String prefix}) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map && data['detail'] != null) {
      final d = data['detail'].toString().trim();
      if (d.isNotEmpty) return d;
    }
    if (isNetworkError(error)) {
      return '$prefix: нет связи с сервером (таймаут). Проверьте интернет или VPN и повторите.';
    }
    return '$prefix: ${humanizeError(error)}';
  }
  return '$prefix: $error';
}

/// Центр WhatsApp-рассылок абонентам (iOS 26 Liquid Glass).
///
/// Возможности:
/// - Подключение WhatsApp по QR-коду (мультитенантная сессия whatsapp-web.js).
/// - Автоматический список всех абонентов с указанным телефоном (и переключение
///   на всех абонентов для быстрого дозаполнения номеров).
/// - Фильтры по сумме долга (`от 5 000 до 10 000 ₽`, `от 10 000 ₽ до ∞`, ручной ввод),
///   по котельной, конкретному дому и поиску.
/// - Выборочная (галочки) или массовая (всем по фильтру) отправка.
/// - Шаблоны с переменными `{{fio}}`, `{{sum}}`, `{{address}}`, `{{apartment}}`,
///   `{{period}}`, живой предпросмотр, антибан-джиттер и журнал доставок.
class WhatsappBroadcastScreen extends ConsumerStatefulWidget {
  final String? initialTitle;
  final String? initialMessage;
  final int? initialLocationId;
  final int? initialBoilerHouseId;
  final List<int>? initialAccountIds;
  final double? initialDebtMin;
  final double? initialDebtMax;

  const WhatsappBroadcastScreen({
    super.key,
    this.initialTitle,
    this.initialMessage,
    this.initialLocationId,
    this.initialBoilerHouseId,
    this.initialAccountIds,
    this.initialDebtMin,
    this.initialDebtMax,
  });

  @override
  ConsumerState<WhatsappBroadcastScreen> createState() =>
      _WhatsappBroadcastScreenState();
}

class _WhatsappBroadcastScreenState
    extends ConsumerState<WhatsappBroadcastScreen>
    with RealtimeScreenMixin<WhatsappBroadcastScreen> {
  String _activeTab = 'recipients'; // recipients | campaigns

  // ── Сессия WhatsApp ──
  WhatsappSessionStatus? _session;
  bool _sessionLoading = true;

  // ── Фильтры получателей ──
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _debtMinCtrl = TextEditingController();
  final TextEditingController _debtMaxCtrl = TextEditingController();
  Timer? _searchDebounce;

  bool _onlyWithPhone = true;
  bool _onlyDebtors = false;
  double? _debtMin;
  double? _debtMax;
  int? _boilerHouseId;
  int? _locationId;
  String _sortBy = 'debt_desc';

  List<Map<String, dynamic>> _boilerHouses = [];
  List<Map<String, dynamic>> _locations = [];

  // ── Список получателей ──
  WhatsappRecipientsPage? _recipientsPage;
  bool _recipientsLoading = true;
  String? _recipientsError;
  bool _selectAllFiltered = true;
  final Set<int> _selectedAccountIds = {};

  // ── Кампании и авто-поллинг ──
  List<WhatsappCampaignItem> _campaigns = [];
  bool _campaignsLoading = false;
  String? _campaignsError;
  Timer? _campaignsPollTimer;
  bool _syncingResidentPhones = false;

  // ── Запомненный черновик сообщения ──
  String? _draftTitle;
  String? _draftMessage;

  bool get _hasInvalidDebtRange =>
      _debtMin != null && _debtMax != null && _debtMin! > _debtMax!;

  @override
  void initState() {
    super.initState();
    _draftTitle = widget.initialTitle;
    _draftMessage = widget.initialMessage;
    _locationId = widget.initialLocationId;
    _boilerHouseId = widget.initialBoilerHouseId;
    _debtMin = widget.initialDebtMin;
    _debtMax = widget.initialDebtMax;
    if (_debtMin != null) {
      _debtMinCtrl.text = _formatNumInput(_debtMin!);
    }
    if (_debtMax != null) {
      _debtMaxCtrl.text = _formatNumInput(_debtMax!);
    }
    if (widget.initialAccountIds != null &&
        widget.initialAccountIds!.isNotEmpty) {
      _selectAllFiltered = false;
      _selectedAccountIds.addAll(widget.initialAccountIds!);
    }

    _loadInitialData();
    subscribeRealtime(
      const {'whatsapp_campaign', 'account'},
      onEvents: (events) {
        if (events.any((e) => e.entityType == 'whatsapp_campaign')) {
          _loadCampaigns(silent: true);
        }
        if (events.any((e) => e.entityType == 'account')) {
          _loadRecipients(silent: true);
        }
      },
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _campaignsPollTimer?.cancel();
    _searchCtrl.dispose();
    _debtMinCtrl.dispose();
    _debtMaxCtrl.dispose();
    super.dispose();
  }

  String _formatNumInput(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  Future<void> _loadInitialData() async {
    await Future.wait([
      _loadSessionStatus(),
      _loadScopeDictionaries(),
      _loadRecipients(),
      _loadCampaigns(silent: true),
    ]);
  }

  Future<void> _loadScopeDictionaries() async {
    final svc = ref.read(whatsappBroadcastServiceProvider);
    try {
      final results = await Future.wait([
        svc.fetchBoilerHouses(),
        svc.fetchLocations(),
      ]);
      if (!mounted) return;
      setState(() {
        _boilerHouses = results[0];
        _locations = results[1];
      });
    } catch (_) {
      // справочники опциональны — не блокируем экран
    }
  }

  Future<void> _loadSessionStatus({bool silent = false}) async {
    if (!silent) setState(() => _sessionLoading = true);
    try {
      final st =
          await ref.read(whatsappBroadcastServiceProvider).getSessionStatus();
      if (!mounted) return;
      setState(() {
        _session = st;
        _sessionLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sessionLoading = false;
        _session = WhatsappSessionStatus(
          orgId: '',
          status: 'gateway_offline',
          lastError: 'Не удалось получить статус WhatsApp: $e',
        );
      });
    }
  }

  Future<void> _loadRecipients({bool silent = false}) async {
    if (_hasInvalidDebtRange) {
      setState(() {
        _recipientsLoading = false;
        _recipientsError = null;
      });
      return;
    }
    if (!silent) {
      setState(() {
        _recipientsLoading = true;
        _recipientsError = null;
      });
    }
    try {
      final page =
          await ref.read(whatsappBroadcastServiceProvider).fetchRecipients(
                onlyWithPhone: _onlyWithPhone,
                onlyDebtors: _onlyDebtors,
                debtMin: _debtMin,
                debtMax: _debtMax,
                boilerHouseId: _boilerHouseId,
                locationId: _locationId,
                search: _searchCtrl.text.trim(),
                sortBy: _sortBy,
                limit: 250,
              );
      if (!mounted) return;
      setState(() {
        _recipientsPage = page;
        _recipientsLoading = false;
        _recipientsError = null;
      });
    } on DioException catch (e) {
      final detail = e.response?.data is Map
          ? (e.response!.data as Map)['detail']?.toString()
          : null;
      if (!mounted) return;
      setState(() {
        _recipientsLoading = false;
        _recipientsError = detail ?? 'Ошибка загрузки абонентов: ${e.message}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recipientsLoading = false;
        _recipientsError = 'Ошибка загрузки: $e';
      });
    }
  }

  Future<void> _loadCampaigns({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _campaignsLoading = true;
        _campaignsError = null;
      });
    }
    try {
      final list =
          await ref.read(whatsappBroadcastServiceProvider).listCampaigns();
      if (!mounted) return;
      setState(() {
        _campaigns = list;
        _campaignsLoading = false;
        _campaignsError = null;
      });
      _syncCampaignPolling();
    } catch (e) {
      if (!mounted) return;
      if (!silent || _campaigns.isEmpty) {
        setState(() {
          _campaignsLoading = false;
          _campaignsError = 'Ошибка загрузки кампаний: $e';
        });
      }
    }
  }

  void _syncCampaignPolling() {
    final hasRunning = _campaigns.any((c) => c.isActive);
    if (hasRunning && _campaignsPollTimer == null) {
      _campaignsPollTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => _loadCampaigns(silent: true),
      );
    } else if (!hasRunning && _campaignsPollTimer != null) {
      _campaignsPollTimer?.cancel();
      _campaignsPollTimer = null;
    }
  }

  void _onDebtTextChanged() {
    final minVal =
        double.tryParse(_debtMinCtrl.text.trim().replaceAll(',', '.'));
    final maxVal =
        double.tryParse(_debtMaxCtrl.text.trim().replaceAll(',', '.'));
    setState(() {
      _debtMin = minVal;
      _debtMax = maxVal;
      if (minVal != null && minVal > 0) {
        _onlyDebtors = false;
      }
    });
    _scheduleReloadRecipients();
  }

  void _applyDebtPreset({
    bool onlyDebtors = false,
    double? min,
    double? max,
  }) {
    setState(() {
      _onlyDebtors = onlyDebtors;
      _debtMin = min;
      _debtMax = max;
      _debtMinCtrl.text = min != null ? _formatNumInput(min) : '';
      _debtMaxCtrl.text = max != null ? _formatNumInput(max) : '';
    });
    _loadRecipients();
  }

  void _swapDebtBounds() {
    if (_debtMin == null || _debtMax == null) return;
    final low = _debtMax!;
    final high = _debtMin!;
    _applyDebtPreset(onlyDebtors: false, min: low, max: high);
  }

  void _scheduleReloadRecipients() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 320), () {
      if (mounted) _loadRecipients();
    });
  }

  Future<void> _openQrConnectSheet() async {
    final connected = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _WhatsappQrSheet(
        ref: ref,
        onOpenProxySettings: _openProxySettingsSheet,
      ),
    );
    await _loadSessionStatus(silent: true);
    if (connected == true && mounted) {
      _toast('WhatsApp успешно подключён!', _kWaDarkGreen);
    }
  }

  Future<void> _openProxySettingsSheet() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _WhatsappProxySheet(
        ref: ref,
        initialProxy: _session?.proxy,
      ),
    );
    if (changed == true && mounted) {
      await _loadSessionStatus(silent: true);
      _toast('Настройки прокси WhatsApp обновлены', _kWaDarkGreen);
    }
  }

  Future<void> _disconnectWhatsapp() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Отключить WhatsApp?'),
        content: const Text(
          'Можно временно остановить сессию (авторизация сохранится) или полностью выйти с удалением привязки.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'pause'),
            child: const Text('Приостановить'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, 'logout'),
            child: const Text('Выйти полностью'),
          ),
        ],
      ),
    );
    if (choice == null) return;
    try {
      final st = await ref
          .read(whatsappBroadcastServiceProvider)
          .disconnectSession(logout: choice == 'logout');
      if (!mounted) return;
      setState(() => _session = st);
      _toast(
        choice == 'logout' ? 'Сессия WhatsApp сброшена' : 'WhatsApp остановлен',
        AppTheme.orange(context),
      );
    } catch (e) {
      if (mounted) _toast('Ошибка отключения: $e', AppTheme.red(context));
    }
  }

  Future<void> _syncResidentPhones() async {
    if (_syncingResidentPhones) return;
    setState(() => _syncingResidentPhones = true);
    try {
      final res = await ref
          .read(whatsappBroadcastServiceProvider)
          .syncResidentPhones();
      if (!mounted) return;
      final updated = (res['updated_accounts'] as num?)?.toInt() ?? 0;
      final checked = (res['checked_residents'] as num?)?.toInt() ?? 0;
      _toast(
        updated > 0
            ? 'Привязано к лицевым счетам: $updated (проверено жильцов: $checked)'
            : 'Все телефоны жильцов уже привязаны (проверено: $checked)',
        _kWaDarkGreen,
      );
      await _loadRecipients(silent: true);
    } catch (e) {
      if (mounted) {
        _toast('Ошибка синхронизации телефонов: $e', AppTheme.red(context));
      }
    } finally {
      if (mounted) setState(() => _syncingResidentPhones = false);
    }
  }

  Future<void> _editRecipientPhone(WhatsappRecipientItem item) async {
    final res = await showAccountPhoneDialog(
      context: context,
      ref: ref,
      accountId: item.accountId,
      currentPhone: item.rawAccountPhone ?? item.phone,
      accountLabel:
          'Л/С ${item.accountNumber ?? '—'} · ${item.fio ?? item.address ?? ''}',
    );
    if (res == null || !mounted) return;
    _toast(
      res.phone != null && res.phone!.isNotEmpty
          ? 'Телефон сохранён: ${res.phoneDisplay ?? res.phone}'
          : 'Телефон удалён из лицевого счёта',
      _kWaDarkGreen,
    );
    await _loadRecipients(silent: true);
  }

  bool _isItemSelected(WhatsappRecipientItem item) {
    if (!item.hasPhone) return false;
    return _selectAllFiltered || _selectedAccountIds.contains(item.accountId);
  }

  void _onToggleSelectAllSwitch(bool selectAll) {
    setState(() {
      _selectAllFiltered = selectAll;
      _selectedAccountIds.clear();
    });
  }

  void _onToggleRecipientCheckbox(WhatsappRecipientItem item, bool checked) {
    if (!item.hasPhone) return;
    setState(() {
      if (_selectAllFiltered && !checked) {
        // Пользователь снял галочку при включённом «Выбрать всех» —
        // переходим в ручной режим со всеми загруженными, кроме снятого.
        _selectAllFiltered = false;
        _selectedAccountIds
          ..clear()
          ..addAll(
            (_recipientsPage?.items ?? const [])
                .where((i) => i.hasPhone && i.accountId != item.accountId)
                .map((i) => i.accountId),
          );
      } else if (!_selectAllFiltered) {
        if (checked) {
          _selectedAccountIds.add(item.accountId);
        } else {
          _selectedAccountIds.remove(item.accountId);
        }
      }
    });
  }

  Future<void> _openComposer({required bool selective}) async {
    if (_hasInvalidDebtRange) {
      _toast('Исправьте диапазон долга «от / до»', AppTheme.orange(context));
      return;
    }

    final selectedIds = selective ? _selectedAccountIds.toList() : null;
    if (selective && (selectedIds == null || selectedIds.isEmpty)) {
      _toast('Выберите хотя бы одного абонента', AppTheme.orange(context));
      return;
    }

    final expectedCount =
        selective ? selectedIds!.length : (_recipientsPage?.withPhoneCount ?? 0);
    if (expectedCount <= 0) {
      _toast(
        'Нет абонентов с указанным телефоном по выбранным фильтрам',
        AppTheme.orange(context),
      );
      return;
    }

    final defaultTitle = _draftTitle?.trim().isNotEmpty == true
        ? _draftTitle!
        : _buildAutoCampaignTitle(selective: selective, count: expectedCount);

    final loadedItems = _recipientsPage?.items ?? const <WhatsappRecipientItem>[];
    final localCandidates = selective
        ? loadedItems
            .where((it) => it.hasPhone && _selectedAccountIds.contains(it.accountId))
            .take(3)
            .toList()
        : loadedItems.where((it) => it.hasPhone).take(3).toList();

    final created = await showModalBottomSheet<WhatsappCampaignItem>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _WhatsappComposerSheet(
        ref: ref,
        session: _session,
        onRequestConnectQr: _openQrConnectSheet,
        initialTitle: defaultTitle,
        initialMessage: _draftMessage,
        accountIds: selectedIds,
        onlyDebtors: selective ? false : _onlyDebtors,
        debtMin: selective ? null : _debtMin,
        debtMax: selective ? null : _debtMax,
        boilerHouseId: selective ? null : _boilerHouseId,
        locationId: selective ? null : _locationId,
        search: selective ? null : _searchCtrl.text.trim(),
        expectedRecipientsCount: expectedCount,
        filterDescription: _buildFilterSummary(selective: selective),
        localPreviewCandidates: localCandidates,
      ),
    );

    if (created != null && mounted) {
      setState(() {
        _activeTab = 'campaigns';
        if (!_selectAllFiltered) {
          _selectedAccountIds.clear();
        }
      });
      _toast(
        'Рассылка «${created.title}» запущена (${created.totalCount} адр.)',
        _kWaDarkGreen,
      );
      await _loadCampaigns();
    }
  }

  String _buildAutoCampaignTitle({
    required bool selective,
    required int count,
  }) {
    if (selective) return 'Выборочная рассылка ($count абон.)';
    if (_debtMin != null && _debtMax != null) {
      return 'Должники ${_formatNumInput(_debtMin!)}–${_formatNumInput(_debtMax!)} ₽';
    }
    if (_debtMin != null) {
      return 'Должники от ${_formatNumInput(_debtMin!)} ₽';
    }
    if (_debtMax != null) {
      return 'Должники до ${_formatNumInput(_debtMax!)} ₽';
    }
    if (_onlyDebtors) return 'Уведомление должникам';
    return 'Объявление абонентам в WhatsApp';
  }

  String _buildFilterSummary({required bool selective}) {
    if (selective) {
      return 'Выборочно: отмечено ${_selectedAccountIds.length} Л/С';
    }
    final parts = <String>['Массово (все с телефоном)'];
    if (_locationId != null) {
      final loc = _locations.firstWhere(
        (e) => (e['id'] as num?)?.toInt() == _locationId,
        orElse: () => const {},
      );
      if (loc['name'] != null) parts.add('Дом: ${loc['name']}');
    } else if (_boilerHouseId != null) {
      final bh = _boilerHouses.firstWhere(
        (e) => (e['id'] as num?)?.toInt() == _boilerHouseId,
        orElse: () => const {},
      );
      final bhLabel = _formatBoilerHouseLabel(bh);
      if (bhLabel.isNotEmpty) parts.add('Котельная: $bhLabel');
    }
    if (_debtMin != null && _debtMax != null) {
      parts.add(
        'Долг ${_formatNumInput(_debtMin!)} – ${_formatNumInput(_debtMax!)} ₽',
      );
    } else if (_debtMin != null) {
      parts.add('Долг от ${_formatNumInput(_debtMin!)} ₽ до ∞');
    } else if (_debtMax != null) {
      parts.add('Долг до ${_formatNumInput(_debtMax!)} ₽');
    } else if (_onlyDebtors) {
      parts.add('Только с долгом (> 0 ₽)');
    }
    return parts.join(' · ');
  }

  Future<void> _cancelCampaign(WhatsappCampaignItem c) async {
    try {
      await ref.read(whatsappBroadcastServiceProvider).cancelCampaign(c.id);
      if (!mounted) return;
      _toast('Рассылка «${c.title}» остановлена', AppTheme.orange(context));
      await _loadCampaigns(silent: true);
    } catch (e) {
      if (mounted) _toast('Ошибка остановки: $e', AppTheme.red(context));
    }
  }

  Future<void> _retryCampaign(WhatsappCampaignItem c) async {
    try {
      await ref.read(whatsappBroadcastServiceProvider).retryFailed(c.id);
      if (!mounted) return;
      _toast('Повторная отправка запущена', _kWaDarkGreen);
      await _loadCampaigns(silent: true);
    } on DioException catch (e) {
      final detail = e.response?.data is Map
          ? (e.response!.data as Map)['detail']?.toString()
          : null;
      if (mounted) {
        _toast(detail ?? 'Ошибка повтора: ${e.message}', AppTheme.red(context));
      }
    } catch (e) {
      if (mounted) _toast('Ошибка повтора: $e', AppTheme.red(context));
    }
  }

  void _openCampaignDetailSheet(WhatsappCampaignItem c) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _WhatsappCampaignDetailSheet(
        ref: ref,
        campaignId: c.id,
        initialTitle: c.title,
      ),
    );
  }

  void _toast(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: color),
    );
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canCreate = perms.hasPermission(PermissionKey.announcementCreate);
    final canEditPhone = perms.hasPermission(PermissionKey.accountUpdate);
    final activeCount = _campaigns.where((c) => c.isActive).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('WhatsApp-рассылка'),
        actions: [
          if (canCreate) ...[
            IosCircleIconButton(
              key: const Key('wa_proxy_settings_btn'),
              icon: Icons.vpn_lock_rounded,
              iconColor: _session?.proxy?.configured == true
                  ? _kWaDarkGreen
                  : AppTheme.orange(context),
              tooltip: _session?.proxy?.configured == true
                  ? 'Прокси WhatsApp: ${_session!.proxy!.summary}'
                  : 'Настроить прокси WhatsApp',
              onPressed: _openProxySettingsSheet,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              key: const Key('wa_sync_residents_btn'),
              icon: _syncingResidentPhones
                  ? Icons.hourglass_top_rounded
                  : Icons.sync_rounded,
              iconColor: _kWaDarkGreen,
              tooltip: 'Подтянуть телефоны зарегистрированных жильцов в Л/С',
              onPressed: _syncingResidentPhones ? null : _syncResidentPhones,
            ),
            const SizedBox(width: 6),
          ],
          IosCircleIconButton(
            key: const Key('wa_refresh_btn'),
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: () {
              _loadSessionStatus(silent: true);
              if (_activeTab == 'recipients') {
                _loadRecipients();
              } else {
                _loadCampaigns();
              }
            },
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          maxWidth: 980,
          child: Column(
            children: [
              // ── Карточка статуса WhatsApp-подключения ──
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: _buildSessionBanner(canCreate: canCreate),
              ),

              // ── Нативный iOS 26 переключатель вкладок ──
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: IosSegmentedControl<String>(
                  segments: {
                    'recipients':
                        'Получатели${_recipientsPage != null ? ' (${_recipientsPage!.total})' : ''}',
                    'campaigns': activeCount > 0
                        ? 'Рассылки · $activeCount акт.'
                        : 'Рассылки (${_campaigns.length})',
                  },
                  selected: _activeTab,
                  onChanged: (val) {
                    setState(() => _activeTab = val);
                    if (val == 'campaigns') {
                      _loadCampaigns();
                    }
                  },
                ),
              ),

              Expanded(
                child: _activeTab == 'recipients'
                    ? _buildRecipientsTab(
                        canCreate: canCreate,
                        canEditPhone: canEditPhone,
                      )
                    : _buildCampaignsTab(canCreate: canCreate),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _activeTab == 'recipients' && canCreate
          ? _buildBottomActionBar()
          : null,
    );
  }

  Widget _buildSessionBanner({required bool canCreate}) {
    final cs = Theme.of(context).colorScheme;
    final st = _session;

    Color accent = AppTheme.orange(context);
    IconData icon = Icons.qr_code_2_rounded;
    String title = 'WhatsApp не подключён';
    String subtitle = 'Отсканируйте QR-код с телефона для запуска рассылок';

    if (_sessionLoading && st == null) {
      accent = AppTheme.accent(context);
      icon = Icons.sync_rounded;
      title = 'Проверка подключения WhatsApp...';
      subtitle = 'Запрашиваем статус шлюза';
    } else if (st != null) {
      if (st.isReady) {
        accent = _kWaGreen;
        icon = Icons.check_circle_rounded;
        title = 'WhatsApp подключён';
        subtitle = [
          if (st.phoneNumber != null && st.phoneNumber!.isNotEmpty)
            formatRuPhoneDisplay(st.phoneNumber),
          if (st.pushname != null && st.pushname!.isNotEmpty) st.pushname!,
        ].join(' · ');
        if (subtitle.isEmpty) subtitle = 'Готов к отправке сообщений';
      } else if (st.hasQr) {
        accent = AppTheme.accent(context);
        icon = Icons.qr_code_scanner_rounded;
        title = 'Ожидает сканирования QR-кода';
        subtitle = 'Нажмите «Показать QR» и отсканируйте в WhatsApp';
      } else if (st.isConnecting) {
        accent = AppTheme.accent(context);
        icon = Icons.hourglass_top_rounded;
        title = 'Подключение к WhatsApp...';
        subtitle = 'Инициализация сессии браузера';
      } else if (st.isGatewayOffline) {
        accent = AppTheme.red(context);
        icon = Icons.cloud_off_rounded;
        title = 'WhatsApp-шлюз не отвечает';
        subtitle = st.lastError ?? 'Проверьте сервис whatsapp-gateway на сервере';
      } else if (st.lastError != null && st.lastError!.isNotEmpty) {
        subtitle = st.lastError!;
      }
    }

    return IosGlassCard(
      key: const Key('wa_session_card'),
      tintColor: accent,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: accent, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withAlpha(170),
                  ),
                ),
                if (st?.proxy != null) ...[
                  const SizedBox(height: 4),
                  InkWell(
                    onTap: canCreate ? _openProxySettingsSheet : null,
                    borderRadius: BorderRadius.circular(8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.vpn_lock_rounded,
                          size: 12.5,
                          color: st!.proxy!.configured
                              ? _kWaDarkGreen
                              : AppTheme.orange(context),
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            st.proxy!.configured
                                ? 'Прокси: ${st.proxy!.summary} (${(st.proxy!.scheme ?? 'http').toUpperCase()}) · Изменить'
                                : 'Прокси не задан · Настроить',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: st.proxy!.configured
                                  ? _kWaDarkGreen
                                  : AppTheme.orange(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (canCreate)
            if (st?.isReady == true)
              OutlinedButton(
                onPressed: _disconnectWhatsapp,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: cs.onSurface.withAlpha(190),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('Отключить'),
              )
            else
              FilledButton.icon(
                key: const Key('wa_connect_qr_btn'),
                onPressed: _openQrConnectSheet,
                icon: const Icon(Icons.qr_code_2_rounded, size: 17),
                label: Text(st?.hasQr == true ? 'Показать QR' : 'Подключить'),
                style: FilledButton.styleFrom(
                  backgroundColor: _kWaDarkGreen,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildRecipientsTab({
    required bool canCreate,
    required bool canEditPhone,
  }) {
    final cs = Theme.of(context).colorScheme;
    final page = _recipientsPage;
    final items = page?.items ?? const [];
    final totalWithPhone = page?.withPhoneCount ?? 0;

    return RefreshIndicator(
      onRefresh: () => _loadRecipients(),
      child: CustomScrollView(
        slivers: [
          // ── Блок фильтров (объекты + диапазон долга + телефон + поиск) ──
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: _buildFiltersCard(),
            ),
          ),

          // ── Панель статистики + тумблер «Выбрать всех / Снять галочки» ──
          if (page != null && !_hasInvalidDebtRange)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: IosGlassCard(
                  key: const Key('wa_selection_toolbar'),
                  tintColor: _selectAllFiltered
                      ? _kWaGreen
                      : (_selectedAccountIds.isNotEmpty
                          ? AppTheme.accent(context)
                          : null),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (canCreate)
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _selectAllFiltered
                                        ? 'Выбрать всех найденных ($totalWithPhone)'
                                        : (_selectedAccountIds.isEmpty
                                            ? 'Галочки сняты со всех'
                                            : 'Выбрано вручную: ${_selectedAccountIds.length} из $totalWithPhone'),
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    _selectAllFiltered
                                        ? 'Выключите тумблер, чтобы снять все галочки и отметить нужных вручную'
                                        : 'Отметьте галочками нужных абонентов (одного или нескольких)',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: cs.onSurface.withAlpha(155),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (!_selectAllFiltered &&
                                _selectedAccountIds.isNotEmpty)
                              TextButton(
                                key: const Key('wa_clear_selection_btn'),
                                onPressed: () =>
                                    setState(() => _selectedAccountIds.clear()),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                child: const Text('Снять'),
                              ),
                            Switch.adaptive(
                              key: const Key('wa_select_all_switch'),
                              value: _selectAllFiltered && totalWithPhone > 0,
                              activeTrackColor: _kWaGreen,
                              onChanged: totalWithPhone > 0
                                  ? _onToggleSelectAllSwitch
                                  : null,
                            ),
                          ],
                        ),
                      if (canCreate) const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IosStatusPill(
                            label: 'С тел.: $totalWithPhone',
                            icon: Icons.phone_rounded,
                            color: _kWaDarkGreen,
                          ),
                          if (page.debtorsCount > 0)
                            IosStatusPill(
                              label:
                                  'Долг: ${formatRub(page.totalDebt)} (${page.debtorsCount})',
                              icon: Icons.account_balance_wallet_rounded,
                              color: AppTheme.red(context),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

          if (_hasInvalidDebtRange)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: IosGlassCard(
                  tintColor: AppTheme.orange(context),
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Icon(
                        Icons.swap_horiz_rounded,
                        color: AppTheme.orange(context),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '«Долг от» (${_formatNumInput(_debtMin!)}) больше «Долг до» (${_formatNumInput(_debtMax!)}).',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        key: const Key('wa_swap_debt_bounds_btn'),
                        onPressed: _swapDebtBounds,
                        child: const Text('Поменять'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (_recipientsLoading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_recipientsError != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Ошибка загрузки',
                  subtitle: _recipientsError!,
                  action: FilledButton.icon(
                    onPressed: _loadRecipients,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                ),
              ),
            )
          else if (items.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: IosEmptyState(
                  icon: Icons.chat_bubble_outline_rounded,
                  iconColor: _kWaDarkGreen,
                  title: _onlyWithPhone
                      ? 'Нет абонентов с телефоном'
                      : 'Абоненты не найдены',
                  subtitle: _onlyWithPhone
                      ? 'Отключите фильтр «Только с телефоном», чтобы быстро добавить номера к лицевым счетам, или измените диапазон долга.'
                      : 'Попробуйте изменить параметры поиска или фильтр по долгам.',
                  action: _onlyWithPhone
                      ? FilledButton.tonalIcon(
                          onPressed: () {
                            setState(() => _onlyWithPhone = false);
                            _loadRecipients();
                          },
                          icon: const Icon(Icons.add_call, size: 18),
                          label: const Text('Показать всех и добавить номера'),
                        )
                      : null,
                ),
              ),
            )
          else ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              sliver: SliverList.separated(
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (_, idx) => _buildRecipientCard(
                  items[idx],
                  canCreate: canCreate,
                  canEditPhone: canEditPhone,
                ),
              ),
            ),
            if (page != null && page.total > items.length)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  child: Text(
                    'Показано ${items.length} из ${page.total}. Массовая отправка «Всем по фильтру» охватит все ${page.withPhoneCount} абонентов с телефоном.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurface.withAlpha(155),
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  String _formatBoilerHouseLabel(Map<String, dynamic> b) {
    final addr = (b['address'] ?? b['name'] ?? '').toString().trim();
    final site = (b['site_number'] ?? '').toString().trim();
    if (addr.isEmpty) return site.isNotEmpty ? 'Уч. $site' : '';
    return site.isNotEmpty ? 'Уч. $site · $addr' : addr;
  }

  Widget _buildFiltersCard() {
    final cs = Theme.of(context).colorScheme;
    final filteredLocations = _boilerHouseId == null
        ? _locations
        : _locations
            .where((l) => (l['boiler_house_id'] as num?)?.toInt() == _boilerHouseId)
            .toList();

    bool isPresetActive({bool debtors = false, double? min, double? max}) =>
        _onlyDebtors == debtors && _debtMin == min && _debtMax == max;

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Поиск ──
          IosSearchBar(
            controller: _searchCtrl,
            hintText: 'Поиск по ФИО, Л/С, адресу или телефону...',
            height: 40,
            onChanged: (_) => _scheduleReloadRecipients(),
            onClear: () => _loadRecipients(),
          ),
          const SizedBox(height: 10),

          // ── Быстрые пресеты по долгам ──
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _debtPresetChip(
                  key: const Key('wa_preset_all'),
                  label: 'Все',
                  selected: isPresetActive(),
                  onTap: () => _applyDebtPreset(),
                ),
                const SizedBox(width: 6),
                _debtPresetChip(
                  key: const Key('wa_preset_debtors'),
                  label: 'С долгом (> 0)',
                  selected: isPresetActive(debtors: true),
                  onTap: () => _applyDebtPreset(onlyDebtors: true),
                ),
                const SizedBox(width: 6),
                _debtPresetChip(
                  key: const Key('wa_preset_1k_5k'),
                  label: '1 000 – 5 000 ₽',
                  selected: isPresetActive(min: 1000, max: 5000),
                  onTap: () => _applyDebtPreset(min: 1000, max: 5000),
                ),
                const SizedBox(width: 6),
                _debtPresetChip(
                  key: const Key('wa_preset_5k_10k'),
                  label: '5 000 – 10 000 ₽',
                  selected: isPresetActive(min: 5000, max: 10000),
                  onTap: () => _applyDebtPreset(min: 5000, max: 10000),
                ),
                const SizedBox(width: 6),
                _debtPresetChip(
                  key: const Key('wa_preset_10k_inf'),
                  label: 'от 10 000 ₽ (∞)',
                  selected: isPresetActive(min: 10000, max: null),
                  onTap: () => _applyDebtPreset(min: 10000, max: null),
                ),
                const SizedBox(width: 6),
                _debtPresetChip(
                  key: const Key('wa_preset_30k_inf'),
                  label: 'от 30 000 ₽ (∞)',
                  selected: isPresetActive(min: 30000, max: null),
                  onTap: () => _applyDebtPreset(min: 30000, max: null),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // ── Точный диапазон долга «от / до (пусто = ∞)» ──
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('wa_debt_min_input'),
                  controller: _debtMinCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => _onDebtTextChanged(),
                  decoration: InputDecoration(
                    labelText: 'Долг от, ₽',
                    hintText: 'например 5000',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const Key('wa_debt_max_input'),
                  controller: _debtMaxCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => _onDebtTextChanged(),
                  decoration: InputDecoration(
                    labelText: 'Долг до, ₽',
                    hintText: 'пусто = ∞',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // ── Котельная / Дом + Тоггл «Только с телефоном» ──
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_boilerHouses.isNotEmpty)
                _scopeDropdown<int?>(
                  label: 'Котельная',
                  value: _boilerHouseId,
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Все котельные'),
                    ),
                    ..._boilerHouses.map(
                      (b) => DropdownMenuItem<int?>(
                        value: (b['id'] as num?)?.toInt(),
                        child: Text(
                          _formatBoilerHouseLabel(b).isNotEmpty
                              ? _formatBoilerHouseLabel(b)
                              : 'Котельная',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _boilerHouseId = v;
                      _locationId = null;
                    });
                    _loadRecipients();
                  },
                ),
              if (filteredLocations.isNotEmpty)
                _scopeDropdown<int?>(
                  label: 'Дом',
                  value: _locationId,
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Все дома'),
                    ),
                    ...filteredLocations.map(
                      (l) => DropdownMenuItem<int?>(
                        value: (l['id'] as num?)?.toInt(),
                        child: Text(
                          (l['name'] ?? 'Дом').toString(),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => _locationId = v);
                    _loadRecipients();
                  },
                ),
              FilterChip(
                key: const Key('wa_only_with_phone_chip'),
                label: Text(
                  _onlyWithPhone
                      ? 'Только с телефоном'
                      : 'Все (включая без тел.)',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                avatar: Icon(
                  _onlyWithPhone ? Icons.phone_rounded : Icons.people_outline,
                  size: 16,
                  color: _onlyWithPhone ? _kWaDarkGreen : cs.onSurface,
                ),
                selected: _onlyWithPhone,
                selectedColor: _kWaGreen.withAlpha(38),
                checkmarkColor: _kWaDarkGreen,
                onSelected: (v) {
                  setState(() => _onlyWithPhone = v);
                  _loadRecipients();
                },
              ),
              _scopeDropdown<String>(
                label: 'Сортировка',
                value: _sortBy,
                items: const [
                  DropdownMenuItem(value: 'debt_desc', child: Text('Долг ↓')),
                  DropdownMenuItem(value: 'debt_asc', child: Text('Долг ↑')),
                  DropdownMenuItem(value: 'address', child: Text('По адресу')),
                  DropdownMenuItem(value: 'fio', child: Text('По ФИО')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => _sortBy = v);
                  _loadRecipients();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _debtPresetChip({
    Key? key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final accent = AppTheme.accent(context);
    return ChoiceChip(
      key: key,
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      selected: selected,
      selectedColor: accent.withAlpha(36),
      onSelected: (_) => onTap(),
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _scopeDropdown<T>({
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 210),
      child: DropdownButtonFormField<T>(
        key: ValueKey<Object?>('$label-$value-${items.length}'),
        initialValue: value,
        isExpanded: true,
        isDense: true,
        items: items,
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 8,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        style: TextStyle(
          fontSize: 12.5,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
  }

  Widget _buildRecipientCard(
    WhatsappRecipientItem item, {
    required bool canCreate,
    required bool canEditPhone,
  }) {
    final cs = Theme.of(context).colorScheme;
    final selected = _isItemSelected(item);
    final hasDebt = item.debtAmount > 0.01;
    final debtColor = hasDebt
        ? AppTheme.red(context)
        : (item.debtAmount < -0.01
            ? AppTheme.systemMint
            : AppTheme.green(context));

    return IosGlassCard(
      key: Key('wa_recipient_${item.accountId}'),
      tintColor: selected ? _kWaGreen : null,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      onTap: (canCreate && item.hasPhone)
          ? () => _onToggleRecipientCheckbox(item, !selected)
          : (canEditPhone && !item.hasPhone
              ? () => _editRecipientPhone(item)
              : null),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (canCreate)
            Checkbox(
              key: Key('wa_check_${item.accountId}'),
              value: selected,
              activeColor: _kWaDarkGreen,
              onChanged: item.hasPhone
                  ? (v) => _onToggleRecipientCheckbox(item, v == true)
                  : null,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.fio?.isNotEmpty == true ? item.fio! : 'Без ФИО',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: debtColor.withAlpha(24),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        hasDebt
                            ? formatRub(item.debtAmount)
                            : (item.debtAmount < -0.01
                                ? 'Аванс ${formatRub(item.debtAmount.abs())}'
                                : '0,00 ₽'),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: debtColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (item.accountNumber != null &&
                        item.accountNumber!.isNotEmpty)
                      'Л/С ${item.accountNumber}',
                    if (item.address != null && item.address!.isNotEmpty)
                      item.address!,
                    if (item.periodLabel.isNotEmpty) item.periodLabel,
                  ].join(' · '),
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withAlpha(155),
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    InkWell(
                      key: Key('wa_edit_phone_${item.accountId}'),
                      onTap: canEditPhone
                          ? () => _editRecipientPhone(item)
                          : null,
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: (item.hasPhone
                                  ? _kWaGreen
                                  : AppTheme.orange(context))
                              .withAlpha(26),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: (item.hasPhone
                                    ? _kWaGreen
                                    : AppTheme.orange(context))
                                .withAlpha(85),
                            width: 0.7,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              item.hasPhone
                                  ? Icons.phone_rounded
                                  : Icons.add_call,
                              size: 12.5,
                              color: item.hasPhone
                                  ? _kWaDarkGreen
                                  : AppTheme.orange(context),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              item.hasPhone
                                  ? (item.phoneDisplay ?? item.phone ?? '')
                                  : '+ Добавить телефон',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: item.hasPhone
                                    ? _kWaDarkGreen
                                    : AppTheme.orange(context),
                              ),
                            ),
                            if (canEditPhone && item.hasPhone) ...[
                              const SizedBox(width: 4),
                              Icon(
                                Icons.edit_rounded,
                                size: 11.5,
                                color: _kWaDarkGreen.withAlpha(190),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (item.phoneSource == 'resident' ||
                        item.phoneSource == 'dossier')
                      Text(
                        item.phoneSource == 'dossier'
                            ? 'из досье жильца'
                            : 'из кабинета жильца',
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurface.withAlpha(130),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomActionBar() {
    final cs = Theme.of(context).colorScheme;
    final selectedCount = _selectedAccountIds.length;
    final totalWithPhone = _recipientsPage?.withPhoneCount ?? 0;

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(
          top: BorderSide(color: AppTheme.glassBorder(context), width: 0.8),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(
                children: [
                  if (_selectAllFiltered) ...[
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('wa_send_mass_btn'),
                        onPressed:
                            (_hasInvalidDebtRange || totalWithPhone <= 0)
                                ? null
                                : () => _openComposer(selective: false),
                        icon: const Icon(Icons.campaign_rounded, size: 19),
                        label: Text(
                          totalWithPhone > 0
                              ? 'Отправить всем выбранным ($totalWithPhone)'
                              : 'Нет получателей с телефоном',
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: _kWaDarkGreen,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: cs.onSurface.withAlpha(28),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ] else if (selectedCount > 0) ...[
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('wa_send_selected_btn'),
                        onPressed: _hasInvalidDebtRange
                            ? null
                            : () => _openComposer(selective: true),
                        icon: const Icon(Icons.send_rounded, size: 18),
                        label: Text(
                          selectedCount == 1
                              ? 'Отправить в WhatsApp (1)'
                              : 'Отправить выбранным ($selectedCount)',
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: _kWaDarkGreen,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ] else ...[
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('wa_send_disabled_btn'),
                        onPressed: null,
                        icon: const Icon(Icons.check_box_outline_blank_rounded, size: 18),
                        label: const Text(
                          'Отметьте абонентов или включите «Выбрать всех»',
                        ),
                        style: FilledButton.styleFrom(
                          disabledBackgroundColor: cs.onSurface.withAlpha(28),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── Вкладка «Рассылки и статус» ───────────────────────────────────────────

  Widget _buildCampaignsTab({required bool canCreate}) {
    if (_campaignsLoading && _campaigns.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_campaignsError != null && _campaigns.isEmpty) {
      return IosEmptyState(
        icon: Icons.error_outline_rounded,
        iconColor: AppTheme.red(context),
        title: 'Ошибка загрузки',
        subtitle: _campaignsError!,
        action: FilledButton.icon(
          onPressed: _loadCampaigns,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );
    }
    if (_campaigns.isEmpty) {
      return IosEmptyState(
        icon: Icons.mark_chat_read_outlined,
        iconColor: _kWaDarkGreen,
        title: 'Рассылок пока нет',
        subtitle:
            'Перейдите во вкладку «Получатели», настройте фильтр и запустите первую WhatsApp-рассылку.',
        action: FilledButton.tonal(
          onPressed: () => setState(() => _activeTab = 'recipients'),
          child: const Text('Перейти к получателям'),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadCampaigns(),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
        itemCount: _campaigns.length,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (_, idx) =>
            _buildCampaignCard(_campaigns[idx], canCreate: canCreate),
      ),
    );
  }

  Widget _buildCampaignCard(
    WhatsappCampaignItem c, {
    required bool canCreate,
  }) {
    final cs = Theme.of(context).colorScheme;
    final (statusLabel, statusColor) = switch (c.status) {
      'running' => ('Отправка...', AppTheme.accent(context)),
      'queued' => ('В очереди', AppTheme.orange(context)),
      'completed' => ('Завершена', _kWaDarkGreen),
      'cancelled' => ('Остановлена', AppTheme.orange(context)),
      'failed' => ('Ошибка', AppTheme.red(context)),
      _ => (c.status, Colors.grey),
    };

    return IosGlassCard(
      key: Key('wa_campaign_${c.id}'),
      tintColor: c.isActive ? AppTheme.accent(context) : null,
      padding: const EdgeInsets.all(14),
      onTap: () => _openCampaignDetailSheet(c),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  c.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IosStatusPill(label: statusLabel, color: statusColor),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            c.messageTemplate,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(175)),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: c.progress.clamp(0.0, 1.0),
              minHeight: 7,
              backgroundColor: cs.onSurface.withAlpha(22),
              valueColor: AlwaysStoppedAnimation<Color>(
                c.failedCount > 0 && c.sentCount == 0
                    ? AppTheme.red(context)
                    : _kWaGreen,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                'Всего: ${c.totalCount}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              Text(
                'Отправлено: ${c.sentCount}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: _kWaDarkGreen,
                ),
              ),
              if (c.failedCount > 0)
                Text(
                  'Ошибок: ${c.failedCount}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.red(context),
                  ),
                ),
              if (c.pendingCount > 0)
                Text(
                  'В очереди: ${c.pendingCount}',
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withAlpha(160),
                  ),
                ),
            ],
          ),
          if (c.lastError != null && c.lastError!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              c.lastError!,
              style: TextStyle(
                fontSize: 12,
                color: AppTheme.red(context),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          if (canCreate) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                if (c.isActive)
                  OutlinedButton.icon(
                    onPressed: () => _cancelCampaign(c),
                    icon: const Icon(Icons.stop_circle_outlined, size: 17),
                    label: const Text('Остановить'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.red(context),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                if (!c.isActive && (c.failedCount > 0 || c.pendingCount > 0))
                  FilledButton.tonalIcon(
                    onPressed: () => _retryCampaign(c),
                    icon: const Icon(Icons.replay_rounded, size: 17),
                    label: const Text('Повторить недоставленные'),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => _openCampaignDetailSheet(c),
                  icon: const Icon(Icons.list_alt_rounded, size: 17),
                  label: const Text('Журнал'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ============================================================================
//  Модальный лист подключения WhatsApp по QR-коду (qr_flutter)
// ============================================================================

class _WhatsappQrSheet extends StatefulWidget {
  final WidgetRef ref;
  final Future<void> Function()? onOpenProxySettings;
  const _WhatsappQrSheet({required this.ref, this.onOpenProxySettings});

  @override
  State<_WhatsappQrSheet> createState() => _WhatsappQrSheetState();
}

class _WhatsappQrSheetState extends State<_WhatsappQrSheet> {
  WhatsappSessionStatus? _status;
  Timer? _pollTimer;
  Timer? _tickTimer;
  Timer? _refreshedBadgeTimer;
  bool _starting = true;
  bool _reloadingQr = false;
  bool _justRefreshed = false;

  String? _lastQrData;
  int _totalTtlSec = 58;
  int _remainingSec = 58;
  bool _hasServerTiming = false;
  bool _qrExpired = false;

  @override
  void initState() {
    super.initState();
    _startTicker();
    _startAndPoll();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _tickTimer?.cancel();
    _refreshedBadgeTimer?.cancel();
    super.dispose();
  }

  void _startTicker() {
    _tickTimer?.cancel();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_status?.hasQr != true || !_hasServerTiming || _qrExpired) return;
      setState(() {
        if (_remainingSec > 1) {
          _remainingSec -= 1;
        } else {
          _remainingSec = 0;
          _qrExpired = true;
        }
      });
    });
  }

  void _applySessionStatus(WhatsappSessionStatus st) {
    final prevQr = _lastQrData;
    _status = st;
    if (st.hasQr) {
      final changed = prevQr != null && prevQr != st.qr;
      _lastQrData = st.qr;
      if (st.qrRemainingSec != null || st.qrExpired) {
        _hasServerTiming = true;
        _totalTtlSec = (st.qrTtlSec ?? 20).clamp(5, 120);
        _remainingSec = (st.qrRemainingSec ?? 0).clamp(0, _totalTtlSec);
        _qrExpired = st.qrExpired || _remainingSec <= 0;
        _startTicker();
      } else if (changed || !_hasServerTiming) {
        // Fallback для старых моков/ответов без полей TTL
        _hasServerTiming = false;
        _totalTtlSec = 58;
        _remainingSec = 58;
        _qrExpired = false;
      }
      if (changed) {
        _justRefreshed = true;
        _refreshedBadgeTimer?.cancel();
        _refreshedBadgeTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _justRefreshed = false);
        });
      }
      _reloadingQr = false;
    } else if (st.isReady || st.status == 'authenticated' || st.status == 'auth_failure') {
      _reloadingQr = false;
    }
  }

  Future<void> _forceReloadQr() async {
    if (_reloadingQr) return;
    _pollTimer?.cancel();
    setState(() {
      _reloadingQr = true;
      _qrExpired = false;
      _justRefreshed = false;
    });
    await _startAndPoll(force: true);
  }

  Future<void> _startAndPoll({bool force = false}) async {
    final svc = widget.ref.read(whatsappBroadcastServiceProvider);
    try {
      var st = await svc.connectSession(force: force);
      if (!mounted) return;

      // Если при открытии окна сервер отдал уже истёкший QR (или ≤ 5 сек до конца),
      // сразу запрашиваем свежий 58-секундный QR, чтобы не сканировать просроченный код.
      final staleOnOpen = !force &&
          st.hasQr &&
          (st.qrExpired || (st.qrRemainingSec != null && st.qrRemainingSec! <= 5));
      if (staleOnOpen) {
        setState(() {
          _starting = false;
          _reloadingQr = true;
        });
        st = await svc.connectSession(force: true);
        if (!mounted) return;
      }

      setState(() {
        _starting = false;
        _applySessionStatus(st);
      });
      if (st.isReady) {
        Navigator.pop(context, true);
        return;
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _reloadingQr = false;
        _status = WhatsappSessionStatus(
          orgId: '',
          status: 'gateway_offline',
          lastError: _formatWaNetworkError(e, prefix: 'Ошибка подключения'),
        );
      });
    }

    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) async {
      try {
        final st = await svc.getSessionStatus();
        if (!mounted) return;
        setState(() => _applySessionStatus(st));
        if (st.isReady) {
          _pollTimer?.cancel();
          Navigator.pop(context, true);
        }
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final st = _status;
    final isExpired = _qrExpired || (st?.qrExpired == true);
    final isWarning = _hasServerTiming && !isExpired && _remainingSec <= 10;
    final progress = _hasServerTiming && _totalTtlSec > 0
        ? (_remainingSec / _totalTtlSec).clamp(0.0, 1.0)
        : 1.0;
    final timerColor = isExpired
        ? AppTheme.red(context)
        : (isWarning ? AppTheme.orange(context) : _kWaDarkGreen);

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurface.withAlpha(55),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const IosSquircleIcon(
                    icon: Icons.qr_code_2_rounded,
                    color: _kWaGreen,
                    size: 40,
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Привязка WhatsApp',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (st?.hasQr == true && !_reloadingQr) ...[
                Stack(
                  alignment: Alignment.center,
                  children: [
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 220),
                      opacity: isExpired ? 0.16 : 1.0,
                      child: Container(
                        key: const Key('wa_qr_container'),
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: AppTheme.cardShadow(context),
                          border: Border.all(
                            color: isExpired
                                ? AppTheme.red(context)
                                : (isWarning
                                    ? AppTheme.orange(context)
                                    : _kWaGreen.withAlpha(90)),
                            width: isExpired || isWarning ? 2 : 1,
                          ),
                        ),
                        child: QrImageView(
                          data: st!.qr!,
                          version: QrVersions.auto,
                          size: 230,
                          backgroundColor: Colors.white,
                        ),
                      ),
                    ),
                    if (_justRefreshed && !isExpired)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _kWaDarkGreen,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.check_rounded, size: 13, color: Colors.white),
                              SizedBox(width: 3),
                              Text(
                                'Обновлён',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (isExpired)
                      Container(
                        key: const Key('wa_qr_expired_overlay'),
                        width: 242,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 18,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .scaffoldBackgroundColor
                              .withAlpha(242),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: AppTheme.red(context).withAlpha(140),
                            width: 1.2,
                          ),
                          boxShadow: AppTheme.cardShadow(context),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.timer_off_rounded,
                              size: 38,
                              color: AppTheme.red(context),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Срок QR-кода истёк',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.red(context),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Обновите код, чтобы привязать телефон',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurface.withAlpha(170),
                              ),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              key: const Key('wa_qr_reload_btn'),
                              onPressed: _forceReloadQr,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Обновить QR'),
                              style: FilledButton.styleFrom(
                                backgroundColor: _kWaDarkGreen,
                                foregroundColor: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_hasServerTiming) ...[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 262),
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 6,
                            backgroundColor: cs.onSurface.withAlpha(24),
                            valueColor: AlwaysStoppedAnimation<Color>(timerColor),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              isExpired
                                  ? Icons.error_outline_rounded
                                  : Icons.timer_outlined,
                              size: 16,
                              color: timerColor,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                isExpired
                                    ? 'Срок истёк — нажмите «Обновить QR»'
                                    : (isWarning
                                        ? 'Истекает через $_remainingSec сек...'
                                        : 'Действителен ещё $_remainingSec сек'),
                                key: const Key('wa_qr_countdown_text'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: timerColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Text(
                  '1. Откройте WhatsApp на телефоне\n'
                  '2. Меню / Настройки → Связанные устройства\n'
                  '3. Нажмите «Привязка устройства» и наведите камеру',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: cs.onSurface.withAlpha(190),
                  ),
                ),
                if (!isExpired) ...[
                  const SizedBox(height: 8),
                  TextButton.icon(
                    key: const Key('wa_qr_manual_refresh_btn'),
                    onPressed: _forceReloadQr,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Сгенерировать новый QR'),
                  ),
                ],
              ] else if (st?.isGatewayOffline == true ||
                  st?.status == 'auth_failure') ...[
                Icon(
                  Icons.cloud_off_rounded,
                  size: 56,
                  color: AppTheme.red(context),
                ),
                const SizedBox(height: 10),
                Text(
                  st?.lastError ?? 'Не удалось инициализировать WhatsApp-шлюз',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.red(context), fontSize: 13.5),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (widget.onOpenProxySettings != null)
                      OutlinedButton.icon(
                        onPressed: () async {
                          await widget.onOpenProxySettings!();
                          if (!mounted) return;
                          setState(() => _starting = true);
                          _pollTimer?.cancel();
                          _startAndPoll(force: true);
                        },
                        icon: const Icon(Icons.vpn_lock_rounded, size: 17),
                        label: const Text('Настроить прокси'),
                      ),
                    FilledButton.icon(
                      onPressed: () {
                        setState(() => _starting = true);
                        _pollTimer?.cancel();
                        _startAndPoll(force: true);
                      },
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Повторить'),
                    ),
                  ],
                ),
              ] else ...[
                const SizedBox(
                  width: 52,
                  height: 52,
                  child: CircularProgressIndicator(color: _kWaDarkGreen),
                ),
                const SizedBox(height: 14),
                Text(
                  _reloadingQr
                      ? 'Обновляем QR-код (обычно 2–12 сек)...'
                      : (_starting
                          ? 'Запускаем сессию WhatsApp...'
                          : (st?.status == 'authenticated'
                              ? 'QR-код отсканирован! Подключаем WhatsApp...'
                              : 'Генерируем QR-код (обычно 5–15 сек)...')),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: st?.status == 'authenticated'
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: st?.status == 'authenticated'
                        ? _kWaDarkGreen
                        : cs.onSurface.withAlpha(185),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
//  Композер рассылки + шаблоны + live предпросмотр
// ============================================================================

class _WhatsappComposerSheet extends StatefulWidget {
  final WidgetRef ref;
  final WhatsappSessionStatus? session;
  final Future<void> Function() onRequestConnectQr;
  final String initialTitle;
  final String? initialMessage;
  final List<int>? accountIds;
  final bool onlyDebtors;
  final double? debtMin;
  final double? debtMax;
  final int? boilerHouseId;
  final int? locationId;
  final String? search;
  final int expectedRecipientsCount;
  final String filterDescription;
  final List<WhatsappRecipientItem> localPreviewCandidates;

  const _WhatsappComposerSheet({
    required this.ref,
    required this.session,
    required this.onRequestConnectQr,
    required this.initialTitle,
    this.initialMessage,
    this.accountIds,
    required this.onlyDebtors,
    this.debtMin,
    this.debtMax,
    this.boilerHouseId,
    this.locationId,
    this.search,
    required this.expectedRecipientsCount,
    required this.filterDescription,
    this.localPreviewCandidates = const [],
  });

  @override
  State<_WhatsappComposerSheet> createState() => _WhatsappComposerSheetState();
}

class _WhatsappComposerSheetState extends State<_WhatsappComposerSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _msgCtrl;

  int _delayMin = 5;
  int _delayMax = 12;

  WhatsappPreviewResponse? _preview;
  bool _previewLoading = false;
  bool _sending = false;
  String? _error;
  WhatsappSessionStatus? _session;

  static const _templates = <(String, String)>[
    (
      'Напоминание о долге',
      '*Здравствуйте, {{fio}}!* 😊\n'
          'Сообщаем вам, что сумма к оплате по адресу: *{{address}}* (Л/С {{account_number}}) за {{period}} составляет *{{sum}} руб.*\n'
          'Просим произвести оплату удобным способом.\n'
          'С уважением,\n*{{org_name}}*',
    ),
    (
      'Досудебное (личное)',
      '*ДОСУДЕБНОЕ УВЕДОМЛЕНИЕ*\n'
          'Дата: {{notice_date}}\n\n'
          '*Кому:* {{fio_dat}}\n'
          '*Адрес:* {{full_address}}\n'
          '*Лицевой счёт:* {{account_number}}\n\n'
          '*Сумма задолженности по состоянию на {{period_ru}}: {{sum_words}}*\n\n'
          '*{{salutation}}*\n\n'
          'За Вашим помещением зафиксирована непогашенная задолженность по оплате жилищно-коммунальных услуг. Отсутствие своевременной оплаты приводит к дефициту средств, необходимых для надлежащего содержания и ремонта общего имущества Вашего дома и бесперебойного предоставления коммунальных услуг. До настоящего времени {{creditor_phrase}} {{creditor_verb_init}} процедуру принудительного взыскания, предоставляя Вам возможность добровольно погасить задолженность.\n\n'
          '*Предлагаем Вам погасить задолженность в добровольном порядке в срок до {{deadline}}.* В противном случае материалы будут переданы в суд для принудительного взыскания. После вынесения судебного акта и возбуждения исполнительного производства Федеральной службой судебных приставов к Вам могут быть применены предусмотренные законом меры принудительного исполнения:\n\n'
          '• *Увеличение суммы взыскания:* {{enforcement_fee_text}}\n'
          '• *Арест счетов и удержание из доходов:* на денежные средства на Ваших банковских счетах и картах судебным приставом-исполнителем может быть наложен арест и обращено взыскание (ст. 70, 81 Федерального закона № 229-ФЗ). С Вашего официального дохода (заработной платы, пенсии) может производиться ежемесячное удержание до 50% до полного погашения задолженности.\n'
          '• *Запрет на регистрационные действия:* в отношении принадлежащего Вам недвижимого имущества и транспортных средств может быть установлен запрет на совершение регистрационных действий (в Росреестре и ГИБДД).\n'
          '• *Ограничение выезда и обращение взыскания на имущество:* при задолженности свыше установленного законом порога Вам может быть временно ограничен выезд за пределы Российской Федерации (ст. 67 Федерального закона № 229-ФЗ), а также может быть обращено взыскание на имущество должника в порядке, установленном законом.\n'
          '{{requisites_block}}\n'
          '*{{org_signature}}*',
    ),
    (
      'Судебный приказ',
      '*УВЕДОМЛЕНИЕ О НАПРАВЛЕНИИ ЗАЯВЛЕНИЯ О ВЫНЕСЕНИИ СУДЕБНОГО ПРИКАЗА*\n'
          'Дата: {{notice_date}}\n\n'
          '*Взыскатель:* {{org_name}}\n'
          '*Должник:* {{fio}}\n'
          '*Адрес:* {{full_address}}\n'
          '*Лицевой счёт:* {{account_number}}\n\n'
          '*{{salutation}}*\n\n'
          'Уведомляем Вас о том, что в связи с непогашением задолженности по оплате жилищно-коммунальных услуг по лицевому счёту *{{account_number}}* ({{full_address}}) подготовлено *Заявление о вынесении судебного приказа* мировому судье (ст. 121–124, 126 ГПК РФ; ст. 153–158 ЖК РФ).\n\n'
          '*Сумма к взысканию с {{fio_gen}}:*\n'
          '— основной долг по состоянию на {{period_ru}}: *{{sum_words}}*;\n'
          '— расходы по уплате государственной пошлины (ст. 88, 98 ГПК РФ, гл. 25.3 НК РФ): *{{state_duty_words}}*;\n'
          '— *Итого к взысканию: {{total_court_sum_words}}* (дополнительно подлежат начислению пени по ч. 14 ст. 155 ЖК РФ и исполнительский сбор ФССП).\n\n'
          'До настоящего времени обязательство по оплате задолженности в полном объёме не исполнено. В соответствии со ст. 126 ГПК РФ судебный приказ выносится без судебного разбирательства и вызова сторон и имеет силу исполнительного документа.\n\n'
          '*Во избежание передачи заявления в суд и дополнительных судебных расходов просим погасить задолженность в срок до {{deadline}}.*\n'
          '{{requisites_block}}\n'
          '*{{org_signature}}*',
    ),
    (
      'Срочное объявление',
      '*Уважаемые жильцы!*\n'
          'Информируем вас по дому *{{house}}*:\n'
          '— укажите текст объявления здесь —\n'
          'С уважением,\n*{{org_name}}*',
    ),
  ];

  static const _variables = <(String, String)>[
    ('{{fio}}', 'ФИО'),
    ('{{sum}}', 'Сумма долга'),
    ('{{sum_words}}', 'Сумма прописью'),
    ('{{address}}', 'Адрес'),
    ('{{house}}', 'Дом'),
    ('{{apartment}}', 'Кв.'),
    ('{{period}}', 'Период'),
    ('{{account_number}}', '№ Л/С'),
    ('{{deadline}}', 'Срок (+15 дн.)'),
    ('{{state_duty}}', 'Госпошлина'),
    ('{{requisites}}', 'Реквизиты'),
    ('{{org_name}}', 'Компания'),
  ];

  static final _serverComputedVarRe = RegExp(
    r'\{\{\s*(fio_dat|fio_gen|salutation|full_address|sum_words|notice_date|deadline|period_ru|creditor_phrase|creditor_verb_init|enforcement_fee_text|requisites|requisites_block|org_signature|state_duty|state_duty_words|total_court_sum|total_court_sum_words)\s*\}\}',
  );

  @override
  void initState() {
    super.initState();
    _session = widget.session;
    _titleCtrl = TextEditingController(text: widget.initialTitle);
    _msgCtrl = TextEditingController(
      text: widget.initialMessage?.trim().isNotEmpty == true
          ? widget.initialMessage!
          : _templates.first.$2,
    );
    _preview = _buildLocalPreview(_msgCtrl.text.trim());
    _refreshSessionStatus();
    _loadPreview();
  }

  Future<void> _refreshSessionStatus() async {
    try {
      final fresh = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .getSessionStatus();
      if (mounted) setState(() => _session = fresh);
    } catch (_) {}
  }

  WhatsappPreviewResponse? _buildLocalPreview(String tpl) {
    if (tpl.isEmpty || widget.localPreviewCandidates.isEmpty) return null;
    if (_serverComputedVarRe.hasMatch(tpl)) return null;
    final samples = widget.localPreviewCandidates.map((r) {
      final sumStr = r.debtAmount.toStringAsFixed(2).replaceAll('.', ',');
      final house = r.locationName ?? r.address ?? '';
      final rendered = tpl
          .replaceAll('{{fio}}', r.fio ?? 'Уважаемый абонент')
          .replaceAll('{{sum}}', sumStr)
          .replaceAll('{{address}}', r.address ?? house)
          .replaceAll('{{house}}', house)
          .replaceAll('{{apartment}}', r.apartment)
          .replaceAll('{{period}}', r.periodLabel)
          .replaceAll('{{account_number}}', r.accountNumber ?? '')
          .replaceAll('{{org_name}}', _session?.pushname ?? 'Управляющая компания');
      return WhatsappPreviewSample(
        accountId: r.accountId,
        accountNumber: r.accountNumber,
        fio: r.fio,
        address: r.address,
        phone: r.phone ?? '',
        phoneDisplay: r.phoneDisplay,
        debtAmount: r.debtAmount,
        renderedMessage: rendered,
      );
    }).toList();
    return WhatsappPreviewResponse(
      totalRecipients: widget.expectedRecipientsCount,
      debtorsCount: samples.where((s) => s.debtAmount > 0.01).length,
      totalDebt: samples.fold(0.0, (a, b) => a + b.debtAmount),
      samples: samples,
    );
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _msgCtrl.dispose();
    super.dispose();
  }

  void _insertVar(String token) {
    final sel = _msgCtrl.selection;
    final text = _msgCtrl.text;
    final insertAt = sel.isValid ? sel.start : text.length;
    final endAt = sel.isValid ? sel.end : text.length;
    final next = text.replaceRange(insertAt, endAt, token);
    _msgCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: insertAt + token.length),
    );
  }

  Future<void> _loadPreview() async {
    final tpl = _msgCtrl.text.trim();
    if (tpl.isEmpty) return;
    final localFallback = _buildLocalPreview(tpl);
    setState(() {
      if (localFallback != null) {
        _preview = localFallback;
        _previewLoading = false;
      } else {
        _previewLoading = true;
      }
      _error = null;
    });
    try {
      final resp =
          await widget.ref.read(whatsappBroadcastServiceProvider).previewCampaign(
                messageTemplate: tpl,
                accountIds: widget.accountIds,
                onlyDebtors: widget.onlyDebtors,
                debtMin: widget.debtMin,
                debtMax: widget.debtMax,
                boilerHouseId: widget.boilerHouseId,
                locationId: widget.locationId,
                search: widget.search,
                sampleLimit: 3,
              );
      if (!mounted) return;
      setState(() {
        _preview = resp;
        _previewLoading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _previewLoading = false;
        _error = _formatWaNetworkError(e, prefix: 'Ошибка предпросмотра');
      });
    }
  }

  Future<void> _launch() async {
    final title = _titleCtrl.text.trim();
    final msg = _msgCtrl.text.trim();
    if (title.isEmpty || msg.isEmpty) {
      setState(() => _error = 'Заполните название и текст сообщения');
      return;
    }

    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final created =
          await widget.ref.read(whatsappBroadcastServiceProvider).createCampaign(
                title: title,
                messageTemplate: msg,
                accountIds: widget.accountIds,
                onlyDebtors: widget.onlyDebtors,
                debtMin: widget.debtMin,
                debtMax: widget.debtMax,
                boilerHouseId: widget.boilerHouseId,
                locationId: widget.locationId,
                search: widget.search,
                delayMinSec: _delayMin,
                delayMaxSec: _delayMax,
                startImmediately: true,
              );
      if (!mounted) return;
      Navigator.pop(context, created);
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) {
        unawaited(_refreshSessionStatus());
      }
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = _formatWaNetworkError(e, prefix: 'Не удалось запустить рассылку');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = _formatWaNetworkError(e, prefix: 'Не удалось запустить рассылку');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final totalRecipients =
        _preview?.totalRecipients ?? widget.expectedRecipientsCount;
    final isWaReady = _session?.isReady == true;

    return DraggableScrollableSheet(
      initialChildSize: 0.9,
      maxChildSize: 0.96,
      minChildSize: 0.6,
      expand: false,
      builder: (ctx, scrollCtrl) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 12, 6),
                child: Row(
                  children: [
                    const IosSquircleIcon(
                      icon: Icons.chat_rounded,
                      color: _kWaGreen,
                      size: 38,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Сообщение в WhatsApp',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '${widget.filterDescription} · $totalRecipients адр.',
                            style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurface.withAlpha(160),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                  children: [
                    if (!isWaReady) ...[
                      IosGlassCard(
                        tintColor: AppTheme.orange(context),
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            Icon(
                              Icons.qr_code_2_rounded,
                              color: AppTheme.orange(context),
                            ),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Text(
                                'WhatsApp не подключён — перед отправкой отсканируйте QR-код.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            FilledButton.tonal(
                              onPressed: () async {
                                await widget.onRequestConnectQr();
                                final fresh = await widget.ref
                                    .read(whatsappBroadcastServiceProvider)
                                    .getSessionStatus();
                                if (mounted) setState(() => _session = fresh);
                              },
                              child: const Text('Подключить'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],

                    TextField(
                      key: const Key('wa_campaign_title_input'),
                      controller: _titleCtrl,
                      decoration: InputDecoration(
                        labelText: 'Название рассылки',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Быстрые шаблоны
                    Text(
                      'Быстрые шаблоны',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface.withAlpha(160),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final (name, body) in _templates)
                          ActionChip(
                            label: Text(name, style: const TextStyle(fontSize: 12)),
                            onPressed: () {
                              _msgCtrl.text = body;
                              _loadPreview();
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    TextField(
                      key: const Key('wa_campaign_message_input'),
                      controller: _msgCtrl,
                      maxLines: 10,
                      minLines: 4,
                      decoration: InputDecoration(
                        labelText: 'Текст сообщения WhatsApp (*жирный*, _курсив_)',
                        alignLabelWithHint: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Вставка переменных
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final (token, caption) in _variables)
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '$caption $token',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            onPressed: () => _insertVar(token),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Антибан-пауза
                    Row(
                      children: [
                        const Icon(Icons.shield_outlined, size: 18, color: _kWaDarkGreen),
                        const SizedBox(width: 6),
                        const Text(
                          'Пауза (антибан):',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final (minS, maxS, lbl) in const [
                                  (3, 7, '3–7 с'),
                                  (5, 12, '5–12 с (рек.)'),
                                  (10, 20, '10–20 с'),
                                ])
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      label: Text(lbl, style: const TextStyle(fontSize: 12)),
                                      selected: _delayMin == minS && _delayMax == maxS,
                                      onSelected: (_) => setState(() {
                                        _delayMin = minS;
                                        _delayMax = maxS;
                                      }),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Живой предпросмотр
                    Row(
                      children: [
                        const Text(
                          'Предпросмотр сообщений',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: _previewLoading ? null : _loadPreview,
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Обновить'),
                        ),
                      ],
                    ),
                    if (_previewLoading)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_preview != null && _preview!.samples.isNotEmpty)
                      ..._preview!.samples.map((s) {
                        final isDark =
                            Theme.of(context).brightness == Brightness.dark;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF075E54).withAlpha(110)
                                : const Color(0xFFDCF8C6),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: _kWaGreen.withAlpha(80),
                              width: 0.7,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${s.fio ?? 'Абонент'} · ${s.phoneDisplay ?? s.phone}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: isDark ? Colors.white70 : _kWaDarkGreen,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                s.renderedMessage,
                                style: const TextStyle(fontSize: 13, height: 1.35),
                              ),
                            ],
                          ),
                        );
                      }),

                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _error!,
                        style: TextStyle(
                          color: AppTheme.red(context),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('wa_launch_campaign_btn'),
                    onPressed: (_sending || totalRecipients <= 0) ? null : _launch,
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded),
                    label: Text(
                      _sending
                          ? 'Запуск рассылки...'
                          : 'Запустить рассылку ($totalRecipients адр.)',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: _kWaDarkGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
//  Лист детального журнала доставок кампании
// ============================================================================

class _WhatsappCampaignDetailSheet extends StatefulWidget {
  final WidgetRef ref;
  final int campaignId;
  final String initialTitle;

  const _WhatsappCampaignDetailSheet({
    required this.ref,
    required this.campaignId,
    required this.initialTitle,
  });

  @override
  State<_WhatsappCampaignDetailSheet> createState() =>
      _WhatsappCampaignDetailSheetState();
}

class _WhatsappCampaignDetailSheetState
    extends State<_WhatsappCampaignDetailSheet> {
  WhatsappCampaignDetail? _detail;
  bool _loading = true;
  String? _statusFilter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final d = await widget.ref
          .read(whatsappBroadcastServiceProvider)
          .getCampaignDetail(
            widget.campaignId,
            statusFilter: _statusFilter,
            limit: 300,
          );
      if (!mounted) return;
      setState(() {
        _detail = d;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final detail = _detail;

    return DraggableScrollableSheet(
      initialChildSize: 0.78,
      maxChildSize: 0.94,
      minChildSize: 0.5,
      expand: false,
      builder: (ctx, scrollCtrl) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        detail?.campaign.title ?? widget.initialTitle,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (code, lbl) in const [
                        (null, 'Все'),
                        ('sent', 'Доставлено'),
                        ('failed', 'Ошибки'),
                        ('pending', 'В очереди'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(lbl, style: const TextStyle(fontSize: 12)),
                            selected: _statusFilter == code,
                            onSelected: (_) {
                              setState(() => _statusFilter = code);
                              _load();
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : (detail == null || detail.recipients.isEmpty)
                        ? const Center(child: Text('Записей нет'))
                        : ListView.separated(
                            controller: scrollCtrl,
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                            itemCount: detail.recipients.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 8),
                            itemBuilder: (_, idx) {
                              final r = detail.recipients[idx];
                              final (lbl, clr) = switch (r.status) {
                                'sent' => ('Отправлено', _kWaDarkGreen),
                                'failed' => ('Ошибка', AppTheme.red(context)),
                                'skipped' => ('Пропущено', Colors.grey),
                                _ => ('В очереди', AppTheme.orange(context)),
                              };
                              return IosGlassCard(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '${r.fio ?? 'Абонент'} · ${r.phoneDisplay ?? r.phone}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              fontSize: 13.5,
                                            ),
                                          ),
                                        ),
                                        IosStatusPill(label: lbl, color: clr),
                                      ],
                                    ),
                                    if (r.address != null &&
                                        r.address!.isNotEmpty)
                                      Text(
                                        'Л/С ${r.accountNumber ?? '—'} · ${r.address}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: cs.onSurface.withAlpha(155),
                                        ),
                                      ),
                                    if (r.errorMessage != null &&
                                        r.errorMessage!.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        r.errorMessage!,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: AppTheme.red(context),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


// ============================================================================
//  Модальный лист настройки прокси для WhatsApp (смена на лету при истечении)
// ============================================================================

class _WhatsappProxySheet extends StatefulWidget {
  final WidgetRef ref;
  final WhatsappProxyConfig? initialProxy;

  const _WhatsappProxySheet({
    required this.ref,
    this.initialProxy,
  });

  @override
  State<_WhatsappProxySheet> createState() => _WhatsappProxySheetState();
}

class _WhatsappProxySheetState extends State<_WhatsappProxySheet> {
  final TextEditingController _proxyCtrl = TextEditingController();
  WhatsappProxyConfig? _current;
  String _scheme = 'auto'; // auto | http | socks5
  bool _loading = false;
  bool _testing = false;
  bool _saving = false;
  String? _testSuccess;
  String? _error;

  @override
  void initState() {
    super.initState();
    _current = widget.initialProxy;
    _refreshCurrent();
  }

  @override
  void dispose() {
    _proxyCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshCurrent() async {
    setState(() => _loading = true);
    try {
      final cfg =
          await widget.ref.read(whatsappBroadcastServiceProvider).getProxyConfig();
      if (!mounted) return;
      setState(() {
        _current = cfg;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _testProxy() async {
    final input = _proxyCtrl.text.trim();
    if (input.isEmpty && _current?.configured != true) {
      setState(() => _error = 'Вставьте строку прокси для проверки');
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
      _testSuccess = null;
    });
    try {
      final res =
          await widget.ref.read(whatsappBroadcastServiceProvider).testProxy(
                proxy: input.isNotEmpty ? input : null,
                scheme: _scheme,
              );
      if (!mounted) return;
      final latency = res['latency_ms'];
      final proto = (res['scheme'] ?? _scheme).toString().toUpperCase();
      setState(() {
        _testing = false;
        _testSuccess =
            'Подключение к WhatsApp успешно ($proto${latency != null ? ' · $latency мс' : ''})';
      });
    } on DioException catch (e) {
      final detail = e.response?.data is Map
          ? (e.response!.data as Map)['detail']?.toString()
          : null;
      if (!mounted) return;
      setState(() {
        _testing = false;
        _error = detail ?? 'Проверка не прошла: ${e.message}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _error = 'Ошибка проверки: $e';
      });
    }
  }

  Future<void> _save({bool clear = false}) async {
    final input = clear ? '' : _proxyCtrl.text.trim();
    if (!clear && input.isEmpty) {
      setState(() => _error = 'Вставьте новый прокси (например 170.246.55.161:9084:login:pass)');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
      _testSuccess = null;
    });
    try {
      await widget.ref.read(whatsappBroadcastServiceProvider).updateProxyConfig(
            proxy: input,
            scheme: _scheme,
            testBeforeSave: !clear,
            restartSession: true,
          );
      if (!mounted) return;
      Navigator.pop(context, true);
    } on DioException catch (e) {
      final detail = e.response?.data is Map
          ? (e.response!.data as Map)['detail']?.toString()
          : null;
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = detail ?? 'Не удалось сохранить прокси: ${e.message}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Ошибка сохранения: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: cs.onSurface.withAlpha(55),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const IosSquircleIcon(
                      icon: Icons.vpn_lock_rounded,
                      color: _kWaDarkGreen,
                      size: 40,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Прокси для WhatsApp',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'Генерация QR и отправка сообщений идут через прокси',
                            style: TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context, false),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                // Текущий статус прокси
                IosGlassCard(
                  tintColor: _current?.configured == true
                      ? _kWaGreen
                      : AppTheme.orange(context),
                  padding: const EdgeInsets.all(12),
                  child: _loading
                      ? const Row(
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 10),
                            Text('Загружаем настройки прокси...'),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _current?.configured == true
                                  ? 'Активный прокси: ${_current!.maskedUrl ?? _current!.summary}'
                                  : 'Прокси не настроен',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _current?.configured == true
                                  ? 'Когда срок истечёт — просто вставьте новый прокси ниже и нажмите «Сохранить».'
                                  : 'Укажите зарубежный HTTP(S) или SOCKS5 IPv4 прокси (MTproto для Telegram не подходит).',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurface.withAlpha(165),
                              ),
                            ),
                          ],
                        ),
                ),
                const SizedBox(height: 14),

                TextField(
                  key: const Key('wa_proxy_input'),
                  controller: _proxyCtrl,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'Новый прокси (вставьте строку целиком)',
                    hintText: '170.246.55.161:9084:login:password',
                    helperText:
                        'Форматы: ip:port:login:pass · socks5://login:pass@ip:port · http://login:pass@ip:port · ip:port',
                    helperMaxLines: 2,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                IosSegmentedControl<String>(
                  segments: const {
                    'auto': 'Авто',
                    'http': 'HTTP(S)',
                    'socks5': 'SOCKS5',
                  },
                  selected: _scheme,
                  onChanged: (v) => setState(() => _scheme = v),
                ),

                if (_testSuccess != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _kWaGreen.withAlpha(28),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _kWaGreen.withAlpha(90)),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.check_circle_rounded,
                          color: _kWaDarkGreen,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _testSuccess!,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: _kWaDarkGreen,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.red(context),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 14),

                Row(
                  children: [
                    OutlinedButton.icon(
                      key: const Key('wa_proxy_test_btn'),
                      onPressed: (_testing || _saving) ? null : _testProxy,
                      icon: _testing
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.network_check_rounded, size: 18),
                      label: const Text('Проверить'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('wa_proxy_save_btn'),
                        onPressed: (_testing || _saving) ? null : () => _save(),
                        icon: _saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.save_rounded, size: 18),
                        label: Text(
                          _saving ? 'Проверка и сохранение...' : 'Сохранить и применить',
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: _kWaDarkGreen,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),

                if (_current?.configured == true && _current?.source == 'org') ...[
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: (_testing || _saving)
                          ? null
                          : () => _save(clear: true),
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.red(context),
                      ),
                      child: const Text('Отключить прокси организации'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
