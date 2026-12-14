import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../services/base_api_service.dart';
import '../services/location_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../utils/gis_dictionaries.dart';
import '../widgets/bulk_fields_sheet.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/house_form_dialog.dart';
import '../widgets/ios_ui.dart';
import 'off_balance_screen.dart';
import 'package:latlong2/latlong.dart';

class AddressBookScreen extends ConsumerStatefulWidget {
  const AddressBookScreen({super.key});

  @override
  ConsumerState<AddressBookScreen> createState() => _AddressBookScreenState();
}

class _AddressBookScreenState extends ConsumerState<AddressBookScreen>
    with RealtimeScreenMixin<AddressBookScreen> {
  List<SavedLocationResponse> _locations = [];
  bool _isLoading = true;
  String? _error;
  String _searchQuery = '';
  Timer? _debounce;
  int _loadRequest = 0;
  bool _windowLoading = false;
  final int _limit = 100;
  bool _hasMore = true;
  bool _isLoadingMore = false;

  // Множественный выбор для пакетного удаления.
  bool _selectionMode = false;
  final Set<int> _selectedIds = {};

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();

  bool _matchesLocationSearch(SavedLocationResponse loc) {
    if (loc.isOffBalanceFor(isRsoOnly: ref.read(currentOrganizationFunctionProvider).isRsoOnly)) {
      return false;
    }
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    final hay =
        '${loc.name} ${loc.cadastralNumber ?? ''} ${loc.managementCompanyName ?? ''}'
            .toLowerCase();
    return hay.contains(q);
  }

  bool _tryPatchLocationsInPlace(List<RealtimeDomainEvent> events) {
    if (_windowLoading || events.isEmpty ||
        events.any((e) => e.isBulkReload || e.entityType != 'saved_location')) {
      return false;
    }
    var current = _locations;
    final loadedIds = current.map((item) => item.id).toSet();
    for (final ev in events) {
      if (!RealtimeListPatcher.canPatchWindow(ev, loadedIds)) return false;
      if (ev.action == RealtimeAction.update) {
        final before = current.where((item) => item.id.toString() == ev.entityId).firstOrNull;
        if (before == null || ev.entityData?['name'] != before.name) return false;
      }
      final patched = RealtimeListPatcher.apply<SavedLocationResponse>(
        current,
        ev,
        idOf: (l) => l.id,
        fromJson: SavedLocationResponse.fromJson,
        matchesFilter: _matchesLocationSearch,
      );
      if (patched == null) return false;
      current = patched;
    }
    if (_hasMore && current.length != _locations.length) return false;
    setState(() {
      _locations = current;
      RealtimeListPatcher.pruneSelection<int, SavedLocationResponse>(
        _selectedIds,
        _locations,
        (l) => l.id,
      );
      if (_selectedIds.isEmpty) _selectionMode = false;
    });
    return true;
  }

  @override
  void initState() {
    super.initState();
    _loadLocations();
    _scrollController.addListener(_onScroll);
    subscribeRealtime(
      const {'saved_location', 'boiler_house', 'management_company', 'account'},
      readsFromServer: true,
      onEvents: (events) {
        if (_tryPatchLocationsInPlace(events)) return;
        _loadLocations(silent: true, preserveWindow: true);
      },
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_isLoadingMore &&
        _hasMore) {
      _loadMore();
    }
  }

  Future<void> _loadLocations({
    bool append = false,
    bool silent = false,
    bool preserveWindow = false,
  }) async {
    final savedOffset = (silent && _scrollController.hasClients)
        ? _scrollController.offset
        : null;
    final fetchLimit = (preserveWindow && !append)
        ? (_locations.length > _limit ? _locations.length : _limit)
        : _limit;
    final request = ++_loadRequest;
    _windowLoading = true;
    final fetchSkip = append ? _locations.length : 0;

    if (!append) {
      if (!silent) {
        setState(() {
          _isLoading = true;
          _error = null;
          _hasMore = true;
        });
      }
    }

    try {
      final locationService = ref.read(locationServiceProvider);
      final results = await locationService.searchHouses(
        skip: fetchSkip,
        limit: fetchLimit,
        q: _searchQuery.isNotEmpty ? _searchQuery : null,
      );

      if (!mounted || request != _loadRequest) return;
      setState(() {
        _error = null;
        if (append) {
          _locations.addAll(results);
          _hasMore = results.length >= _limit;
        } else {
          _locations = results;
          _hasMore = results.length >= fetchLimit;
        }
        RealtimeListPatcher.pruneSelection<int, SavedLocationResponse>(
          _selectedIds,
          _locations,
          (l) => l.id,
        );
        if (_selectedIds.isEmpty) _selectionMode = false;
        _isLoading = false;
        _isLoadingMore = false;
      });
      if (savedOffset != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && request == _loadRequest && _scrollController.hasClients) {
            final maxExt = _scrollController.position.maxScrollExtent;
            _scrollController.jumpTo(savedOffset.clamp(0.0, maxExt));
          }
        });
      }
    } catch (e) {
      if (!mounted || request != _loadRequest) return;
      setState(() {
        if (!silent || _locations.isEmpty) _error = _dioMessage(e);
        _isLoading = false;
        _isLoadingMore = false;
      });
    } finally {
      if (request == _loadRequest) _windowLoading = false;
    }
  }

  Future<void> _loadMore() async {
    if (_windowLoading) return;
    setState(() => _isLoadingMore = true);
    await _loadLocations(append: true);
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      _searchQuery = query;
      _loadLocations();
    });
  }

  // ── Удаление ──

  Future<void> _deleteSingle(SavedLocationResponse loc) async {
    final canDelete = loc.canDelete ?? true;
    if (!canDelete) {
      // Предупреждение: данные есть.
      await _confirmForceDelete(loc);
      return;
    }

    final confirmed = await _showSimpleConfirm(
      'Удалить «${loc.name}»?',
      'Адрес будет удалён из справочника.',
    );
    if (confirmed != true || !mounted) return;

    try {
      final svc = ref.read(locationServiceProvider);
      await svc.deleteSavedLocation(loc.id);
      _loadLocations();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('🗑️ ${loc.name} удалён'), backgroundColor: AppTheme.green(context)),
        );
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) {
        if (mounted) await _confirmForceDelete(loc);
      } else {
        _showError(e);
      }
    } catch (e) {
      _showError(e);
    }
  }

  Future<void> _confirmForceDelete(SavedLocationResponse loc) async {
    final detail = _buildBlockerText(loc);
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить «${loc.name}»?',
      message: '$detail\n\n'
          'Лицевые счета, начисления и оплаты будут удалены БЕЗВОЗВРАТНО. '
          'Если дом действительно лишний — перенесите счета в нужный дом или подтвердите удаление.',
      confirmLabel: 'ВСЁ РАВНО УДАЛИТЬ',
      isDestructive: true,
      icon: Icons.warning_amber_rounded,
    );
    if (!confirmed || !mounted) return;

    try {
      final svc = ref.read(locationServiceProvider);
      await svc.deleteSavedLocation(loc.id, force: true);
      _loadLocations();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('🗑️ ${loc.name} удалён (force)'), backgroundColor: AppTheme.orange(context)),
        );
      }
    } catch (e) {
      _showError(e);
    }
  }

  String _buildBlockerText(SavedLocationResponse loc) {
    final parts = <String>[];
    final acc = loc.accountsCount ?? 0;
    final tar = loc.tariffsCount ?? 0;
    if (acc > 0) parts.add('лицевых счетов: $acc');
    if (tar > 0) parts.add('тарифов: $tar');
    if (parts.isEmpty) return 'С домом связаны данные.';
    return 'С домом связаны: ${parts.join(", ")}.';
  }

  // ── Пакетное удаление ──

  /// Удалить все адреса, не привязанные ни к одной котельной.
  ///
  /// Сначала считаем (dry_run) и показываем оператору, сколько адресов
  /// уйдёт и сколько останется из-за данных: без этого числа кнопка
  /// «удалить всё» — лотерея.
  Future<void> _deleteUnlinked() async {
    final svc = ref.read(locationServiceProvider);

    Map<String, dynamic> preview;
    try {
      preview = await svc.deleteUnlinkedLocations(dryRun: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Не удалось посчитать: $e'),
        backgroundColor: AppTheme.red(context),
      ));
      return;
    }

    final total = (preview['unlinked_total'] as num?)?.toInt() ?? 0;
    final willDelete = (preview['will_delete'] as num?)?.toInt() ?? 0;
    final withData = (preview['with_data'] as num?)?.toInt() ?? 0;

    if (!mounted) return;
    if (total == 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Все адреса привязаны к котельным — удалять нечего'),
      ));
      return;
    }

    final lines = <String>[
      'Не привязано к котельным: $total',
      'Будет удалено: $willDelete',
      if (withData > 0)
        '\nОстанется $withData — на них есть лицевые счета, тарифы, '
            'инциденты или документы.',
      '\nДействие безвозвратно.',
    ];
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить адреса без котельной?',
      message: lines.join('\n'),
      confirmLabel: 'Удалить $willDelete',
      isDestructive: true,
      icon: Icons.cleaning_services_rounded,
    );
    if (!confirmed || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final result = await svc.deleteUnlinkedLocations();
      final deleted = (result['deleted'] as num?)?.toInt() ?? 0;
      final skipped = (result['skipped_with_data'] as num?)?.toInt() ?? 0;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          'Удалено адресов: $deleted'
          '${skipped > 0 ? ', оставлено с данными: $skipped' : ''}',
        ),
        backgroundColor: AppTheme.green(context),
      ));
      await _loadLocations();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Удаление не прошло: $e'),
        backgroundColor: AppTheme.red(context),
      ));
    }
  }

  Future<void> _bulkDelete() async {
    if (_selectedIds.isEmpty) return;

    final confirmed = await _showSimpleConfirm(
      'Удалить ${_selectedIds.length} адресов?',
      'Адреса со связанными данными потребуют отдельного подтверждения.',
    );
    if (confirmed != true || !mounted) return;

    try {
      final svc = ref.read(locationServiceProvider);

      // 1. Первый проход — без force. Пустые удалятся, занятые пропустятся.
      final result = await svc.bulkDeleteLocations(_selectedIds.toList());
      final deleted = result['deleted'] as int? ?? 0;
      final skippedList = (result['skipped'] as List?) ?? [];

      if (skippedList.isNotEmpty && mounted) {
        // 2. Есть пропущенные — предлагаем force-удаление.
        final skippedIds = skippedList
            .map((e) => (e as Map)['id'] as int)
            .toList();
        final forceConfirm = await showIosConfirmDialog(
          context,
          title: '⚠️ Дома с данными',
          message: 'Удалено: $deleted\n'
              'Пропущено: ${skippedList.length} (есть ЛС/тарифы)\n\n'
              'Удалить пропущенные вместе со всеми данными? '
              'Это безвозвратно.',
          cancelLabel: 'Оставить',
          confirmLabel: 'Удалить всё',
          isDestructive: true,
          icon: Icons.warning_amber_rounded,
        );

        if (forceConfirm && mounted) {
          final forceResult = await svc.bulkDeleteLocations(
            skippedIds, force: true,
          );
          if (!mounted) return;
          final forceDeleted = forceResult['deleted'] as int? ?? 0;

          setState(() {
            _selectionMode = false;
            _selectedIds.clear();
          });
          _loadLocations();

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                '🗑️ Удалено: ${deleted + forceDeleted}',
              ),
              backgroundColor: AppTheme.green(context),
              duration: const Duration(seconds: 4),
            ));
          }
          return;
        }
      }

      if (!mounted) return;
      // Без force-retry — просто показываем результат первого прохода.
      setState(() {
        _selectionMode = false;
        _selectedIds.clear();
      });
      _loadLocations();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('🗑️ Удалено: $deleted, пропущено: ${skippedList.length}'),
          backgroundColor: skippedList.isNotEmpty
              ? AppTheme.orange(context)
              : AppTheme.green(context),
          duration: const Duration(seconds: 4),
        ));
      }
    } catch (e) {
      _showError(e);
    }
  }

  // ── Создание / Редактирование ──

  Future<void> _openOffBalance() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const OffBalanceScreen()),
    );
    if (mounted) await _loadLocations(silent: true, preserveWindow: true);
  }

  Future<void> _openAddDialog() async {
    final result = await showDialog<SavedLocationResponse>(
      context: context,
      builder: (_) => HouseFormDialog(
        position: const LatLng(42.9831, 47.5075), // Махачкала по умолчанию
        boilerHouseId: 0, // HouseFormDialog required int; 0 = без котельной
        initialLocation: null,
      ),
    );
    if (!mounted || result == null) return;
    final isRsoOnly = ref.read(currentOrganizationFunctionProvider).isRsoOnly;
    if (result.isOffBalanceFor(isRsoOnly: isRsoOnly)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Дом «${result.name}» сохранён в разделе «Снятые с баланса».'),
        action: SnackBarAction(label: 'Открыть', onPressed: _openOffBalance),
      ));
    }
    await _loadLocations();
  }

  Future<void> _openEditDialog(SavedLocationResponse loc) async {
    final result = await showDialog<SavedLocationResponse>(
      context: context,
      builder: (_) => HouseFormDialog(
        position: LatLng(loc.latitude, loc.longitude),
        boilerHouseId: loc.boilerHouseId ?? 0,
        initialLocation: loc,
      ),
    );
    if (result != null) _loadLocations();
  }

  // ── Helpers ──

  Future<bool?> _showSimpleConfirm(String title, String content) {
    return showIosConfirmDialog(
      context,
      title: title,
      message: content,
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
  }

  String _dioMessage(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data['detail'] != null) return data['detail'].toString();
      return e.message ?? e.toString();
    }
    return e.toString();
  }

  void _showError(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('❌ ${_dioMessage(e)}'),
      backgroundColor: AppTheme.red(context),
    ));
  }

  // ── UI ──

  /// Массовая простановка полей домам.
  ///
  /// Только ОБЩИЕ для группы поля: название, координаты, ФИАС и
  /// кадастровый номер у каждого дома свои — пачкой их писать нельзя.
  Future<void> _bulkFill() async {
    const yesNo = ['Да', 'Нет'];
    final fields = <BulkField>[
      BulkField('gis_state', 'Состояние', options: gisStates,
          help: 'Лист «Характеристики МКД», обязательно для УО'),
      BulkField('gis_lifecycle_stage', 'Стадия жизненного цикла',
          options: gisLifecycleStages),
      BulkField('gis_timezone', 'Часовая зона',
          options: [for (final z in gisTimezones) z.id],
          help: 'В файл уходит город этой зоны — так требует портал'),
      const BulkField('gis_oktmo', 'ОКТМО', hint: '82701000',
          help: 'Код нижнего уровня: 8 или 11 цифр'),
      const BulkField('gis_cultural_heritage',
          'Объект культурного наследия', options: yesNo),
      const BulkField('gis_federal_property',
          'Собственность субъекта РФ', options: yesNo),
      const BulkField('gis_municipal_property',
          'Муниципальная собственность', options: yesNo),
      BulkField('gis_hostel_type', 'Тип общежития',
          options: gisHostelTypes,
          help: 'Заполняется, только если дом — общежитие'),
      const BulkField('floors', 'Этажей', hint: '5', number: true),
      const BulkField('underground_floors', 'Подземных этажей', hint: '0',
          number: true),
      const BulkField('year_built', 'Год ввода в эксплуатацию', hint: '1973',
          number: true, help: 'Портал принимает 1600–2215'),
      const BulkField('housing_type', 'Тип жилья',
          options: ['privatized', 'municipal', 'departmental']),
      const BulkField('stove_type', 'Тип плит',
          options: ['gas', 'electric', 'mixed']),
      const BulkField('provides_heating', 'Поставляется отопление',
          options: yesNo),
      const BulkField('provides_hot_water', 'Поставляется ГВС',
          options: yesNo),
    ];

    final applied = await showBulkFieldsSheet(
      context: context,
      title: 'Заполнить поля у домов',
      count: _selectedIds.length,
      fields: fields,
      onSubmit: (payload, {required overwrite, required dryRun}) async {
        final response = await ref.read(dioProvider).post(
              '/locations/bulk-update',
              data: {
                'location_ids': _selectedIds.toList(),
                'fields': payload,
                'overwrite': overwrite,
                'dry_run': dryRun,
              },
              options: Options(receiveTimeout: const Duration(minutes: 5)),
            );
        return (response.data as Map).cast<String, dynamic>();
      },
    );

    if (mounted && applied) {
      setState(() {
        _selectionMode = false;
        _selectedIds.clear();
      });
      await _loadLocations();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasRso = ref.watch(currentOrganizationFunctionProvider).hasRso;
    ref.listen(currentOrganizationFunctionProvider, (_, _) => _loadLocations(silent: true));
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        leading: _selectionMode
            ? Center(
                child: IosCircleIconButton(
                  icon: Icons.close_rounded,
                  tooltip: 'Отмена',
                  onPressed: () {
                    setState(() {
                      _selectionMode = false;
                      _selectedIds.clear();
                    });
                  },
                ),
              )
            : null,
        title: Text(
          _selectionMode
              ? 'Выбрано: ${_selectedIds.length}'
              : 'База адресов',
        ),
        actions: [
          if (_selectionMode && _selectedIds.isNotEmpty) ...[
            // Массовая правка сведений ГИС: состояние, стадия, часовая
            // зона и признаки собственности у домов одной организации
            // совпадают, а заполнялись по карточке на дом.
            IosCircleIconButton(
              icon: Icons.edit_note_rounded,
              tooltip: 'Заполнить поля',
              onPressed: _bulkFill,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.delete_outline_rounded,
              iconColor: AppTheme.red(context),
              tooltip: 'Удалить выбранные',
              onPressed: _bulkDelete,
            ),
            const SizedBox(width: 12),
          ],
          if (!_selectionMode) ...[
            if (hasRso)
              IosCircleIconButton(
                icon: Icons.domain_disabled_outlined,
                tooltip: 'Снятые с баланса',
                onPressed: _openOffBalance,
              )
            else
              IosCircleIconButton(
                icon: Icons.cleaning_services_outlined,
                tooltip: 'Удалить все адреса без котельной',
                onPressed: _deleteUnlinked,
              ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.add_rounded,
              tooltip: 'Добавить адрес',
              onPressed: _openAddDialog,
            ),
            const SizedBox(width: 12),
          ],
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              // Поиск
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: IosSearchBar(
                  controller: _searchController,
                  hintText: 'Поиск по названию...',
                  onChanged: (q) {
                    setState(() {});
                    _onSearchChanged(q);
                  },
                ),
              ),
              // Список
              Expanded(child: _buildBody(theme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return IosEmptyState(
        icon: Icons.error_outline_rounded,
        iconColor: AppTheme.red(context),
        title: 'Ошибка загрузки',
        subtitle: _error!,
        action: FilledButton.icon(
          onPressed: _loadLocations,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );
    }
    if (_locations.isEmpty) {
      return IosEmptyState(
        icon: Icons.home_outlined,
        iconColor: AppTheme.accent(context),
        title: _searchQuery.isNotEmpty ? 'Ничего не найдено' : 'Адресов нет',
        subtitle: _searchQuery.isNotEmpty
            ? 'Попробуйте изменить запрос'
            : ref.read(currentOrganizationFunctionProvider).isRsoOnly
                ? 'Проверьте дома без котельной в разделе «Снятые с баланса».'
                : 'Добавьте адрес нажав + в правом верхнем углу',
      );
    }

    return RefreshIndicator(
      onRefresh: _loadLocations,
      child: ListView.builder(
        controller: _scrollController,
        itemCount: _locations.length + (_hasMore ? 1 : 0),
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
        itemBuilder: (context, index) {
          if (index >= _locations.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            );
          }
          return _buildLocationTile(_locations[index], theme);
        },
      ),
    );
  }

  Future<void> _moveToOffBalance(SavedLocationResponse loc) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Снять дом с баланса?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Дом «${loc.name}» будет перенесён в «Снятые с баланса» и исключён из главного экрана, ПД, ЛС, отчётов и ГИС ЖКХ.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                maxLength: 60,
                decoration: const InputDecoration(
                  labelText: 'Причина (необязательно)',
                  hintText: 'Например: дом снесён или передан в другую УК',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.orange(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Снять с баланса'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirmed != true || !mounted) return;

    try {
      await ref.read(locationServiceProvider).setOffBalance(
            loc.id,
            isOffBalance: true,
            reason: reason.isNotEmpty ? reason : null,
          );
      if (!mounted) return;
      setState(() {
        _locations.removeWhere((l) => l.id == loc.id);
        _selectedIds.remove(loc.id);
        if (_selectedIds.isEmpty) _selectionMode = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Дом «${loc.name}» снят с баланса и исключён из отчётов и ГИС ЖКХ'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка: $e'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  Widget _buildLocationTile(SavedLocationResponse loc, ThemeData theme) {
    final isSelected = _selectedIds.contains(loc.id);
    final canUpdate = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.savedLocationUpdate);
    final canDel = loc.canDelete ?? true;
    final accCount = loc.accountsCount ?? 0;
    final tarCount = loc.tariffsCount ?? 0;
    final iconColor = loc.boilerHouseId != null
        ? AppTheme.green(context)
        : (canDel ? AppTheme.accent(context) : AppTheme.orange(context));

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      tintColor: isSelected ? AppTheme.accent(context) : null,
      child: ListTile(
        leading: _selectionMode
            ? Checkbox(
                value: isSelected,
                onChanged: (_) => _toggleSelection(loc.id),
              )
            : IosSquircleIcon(
                icon: loc.boilerHouseId != null
                    ? Icons.home_rounded
                    : (canDel ? Icons.home_outlined : Icons.home_work_rounded),
                color: iconColor,
                size: 36,
              ),
        title: Text(
          loc.name,
          style: TextStyle(
            color: theme.colorScheme.onSurface,
            fontSize: 15,
            fontWeight: FontWeight.w500,
          ),
        ),
        subtitle: Text(
          'ЛС: $accCount · тарифов: $tarCount',
          style: TextStyle(
            color: theme.colorScheme.onSurface.withAlpha(135),
            fontSize: 12,
          ),
        ),
        trailing: _selectionMode
            ? null
            : PopupMenuButton<String>(
                icon: Icon(Icons.more_horiz_rounded, color: theme.colorScheme.onSurface.withAlpha(135)),
                onSelected: (action) {
                  switch (action) {
                    case 'edit':
                      _openEditDialog(loc);
                      break;
                    case 'off_balance':
                      _moveToOffBalance(loc);
                      break;
                    case 'delete':
                      _deleteSingle(loc);
                      break;
                    case 'select':
                      setState(() {
                        _selectionMode = true;
                        _selectedIds.add(loc.id);
                      });
                      break;
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'edit', child: Text('Изменить')),
                  if (canUpdate)
                    PopupMenuItem(
                      value: 'off_balance',
                      child: Text(
                        'Снять с баланса',
                        style: TextStyle(color: AppTheme.orange(context)),
                      ),
                    ),
                  PopupMenuItem(value: 'delete', child: Text('Удалить', style: TextStyle(color: AppTheme.red(context)))),
                  const PopupMenuItem(value: 'select', child: Text('Выбрать')),
                ],
              ),
        onTap: () {
          if (_selectionMode) {
            _toggleSelection(loc.id);
          } else {
            _openEditDialog(loc);
          }
        },
        onLongPress: () {
          if (!_selectionMode) {
            setState(() {
              _selectionMode = true;
              _selectedIds.add(loc.id);
            });
          }
        },
      ),
    );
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
}
