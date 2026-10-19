import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import '../models/location_models.dart';
import '../services/base_api_service.dart';
import '../services/location_service.dart';
import '../utils/gis_dictionaries.dart';
import '../widgets/bulk_fields_sheet.dart';
import '../utils/app_theme.dart';
import '../widgets/house_form_dialog.dart';
import 'package:latlong2/latlong.dart';

class AddressBookScreen extends ConsumerStatefulWidget {
  const AddressBookScreen({super.key});

  @override
  ConsumerState<AddressBookScreen> createState() => _AddressBookScreenState();
}

class _AddressBookScreenState extends ConsumerState<AddressBookScreen> {
  List<SavedLocationResponse> _locations = [];
  bool _isLoading = true;
  String? _error;
  String _searchQuery = '';
  Timer? _debounce;
  int _skip = 0;
  final int _limit = 100;
  bool _hasMore = true;
  bool _isLoadingMore = false;

  // Множественный выбор для пакетного удаления.
  bool _selectionMode = false;
  final Set<int> _selectedIds = {};

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadLocations();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scrollController.dispose();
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

  Future<void> _loadLocations({bool append = false}) async {
    if (!append) {
      setState(() {
        _isLoading = true;
        _error = null;
        _skip = 0;
        _hasMore = true;
      });
    }

    try {
      final locationService = ref.read(locationServiceProvider);
      final results = await locationService.searchHouses(
        skip: _skip,
        limit: _limit,
        q: _searchQuery.isNotEmpty ? _searchQuery : null,
      );

      if (!mounted) return;
      setState(() {
        if (append) {
          _locations.addAll(results);
        } else {
          _locations = results;
        }
        _hasMore = results.length >= _limit;
        _isLoading = false;
        _isLoadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _dioMessage(e);
        _isLoading = false;
        _isLoadingMore = false;
      });
    }
  }

  Future<void> _loadMore() async {
    setState(() => _isLoadingMore = true);
    _skip += _limit;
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
          SnackBar(content: Text('🗑️ ${loc.name} удалён'), backgroundColor: AppTheme.successGreen),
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
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Row(children: [
          const Icon(Icons.warning_amber, color: Colors.red, size: 28),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Удалить «${loc.name}»?',
              style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface, fontSize: 18),
            ),
          ),
        ]),
        content: Text(
          '$detail\n\n'
          'Лицевые счета, начисления и оплаты будут удалены БЕЗВОЗВРАТНО. '
          'Если дом действительно лишний — перенесите счета в нужный дом или подтвердите удаление.',
          style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface.withAlpha(180)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ВСЁ РАВНО УДАЛИТЬ', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final svc = ref.read(locationServiceProvider);
      await svc.deleteSavedLocation(loc.id, force: true);
      _loadLocations();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('🗑️ ${loc.name} удалён (force)'), backgroundColor: Colors.orange),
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
        backgroundColor: Colors.red.shade700,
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

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить адреса без котельной?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Не привязано к котельным: $total'),
            Text('Будет удалено: $willDelete'),
            if (withData > 0) ...[
              const SizedBox(height: 8),
              Text(
                'Останется $withData — на них есть лицевые счета, тарифы, '
                'инциденты или документы.',
                style: const TextStyle(fontSize: 12.5),
              ),
            ],
            const SizedBox(height: 8),
            const Text(
              'Действие безвозвратно.',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Удалить $willDelete',
                style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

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
        backgroundColor: Colors.green.shade700,
      ));
      await _loadLocations();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Удаление не прошло: $e'),
        backgroundColor: Colors.red.shade700,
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
        final forceConfirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('⚠️ Дома с данными'),
            content: Text(
              'Удалено: $deleted\n'
              'Пропущено: ${skippedList.length} (есть ЛС/тарифы)\n\n'
              'Удалить пропущенные вместе со всеми данными? '
              'Это безвозвратно.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Оставить'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Удалить всё',
                    style: TextStyle(color: Colors.red)),
              ),
            ],
          ),
        );

        if (forceConfirm == true && mounted) {
          final forceResult = await svc.bulkDeleteLocations(
            skippedIds, force: true,
          );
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
              backgroundColor: AppTheme.successGreen,
              duration: const Duration(seconds: 4),
            ));
          }
          return;
        }
      }

      // Без force-retry — просто показываем результат первого прохода.
      setState(() {
        _selectionMode = false;
        _selectedIds.clear();
      });
      _loadLocations();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('🗑️ Удалено: $deleted, пропущено: ${skippedList.length}'),
          backgroundColor: skippedList.isNotEmpty ? Colors.orange : AppTheme.successGreen,
          duration: const Duration(seconds: 4),
        ));
      }
    } catch (e) {
      _showError(e);
    }
  }

  // ── Создание / Редактирование ──

  Future<void> _openAddDialog() async {
    final result = await showDialog<SavedLocationResponse>(
      context: context,
      builder: (_) => HouseFormDialog(
        position: const LatLng(42.9831, 47.5075), // Махачкала по умолчанию
        boilerHouseId: 0, // HouseFormDialog required int; 0 = без котельной
        initialLocation: null,
      ),
    );
    if (result != null) _loadLocations();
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
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Text(title, style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface)),
        content: Text(content, style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface.withAlpha(180))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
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
      backgroundColor: Colors.red,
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

    if (applied) {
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
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.scaffoldBackgroundColor,
        leading: IconButton(
          icon: Icon(
            _selectionMode ? Icons.close : Icons.arrow_back,
            color: theme.colorScheme.onSurface,
          ),
          onPressed: () {
            if (_selectionMode) {
              setState(() {
                _selectionMode = false;
                _selectedIds.clear();
              });
            } else {
              Navigator.pop(context);
            }
          },
        ),
        title: Text(
          _selectionMode
              ? 'Выбрано: ${_selectedIds.length}'
              : 'База адресов',
          style: TextStyle(color: theme.colorScheme.onSurface, fontWeight: FontWeight.w600),
        ),
        centerTitle: true,
        actions: [
          if (_selectionMode && _selectedIds.isNotEmpty) ...[
            // Массовая правка сведений ГИС: состояние, стадия, часовая
            // зона и признаки собственности у домов одной организации
            // совпадают, а заполнялись по карточке на дом.
            IconButton(
              icon: const Icon(Icons.edit_note),
              tooltip: 'Заполнить поля',
              onPressed: _bulkFill,
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline, color: Colors.red),
              tooltip: 'Удалить выбранные',
              onPressed: _bulkDelete,
            ),
          ],
          if (!_selectionMode) ...[
            // Чистка справочника: адреса без котельной организация не
            // обслуживает, а копятся они сотнями — импортом и поиском
            // по карте.
            IconButton(
              icon: Icon(Icons.cleaning_services_outlined,
                  color: theme.colorScheme.onSurface),
              tooltip: 'Удалить все адреса без котельной',
              onPressed: _deleteUnlinked,
            ),
            IconButton(
              icon: Icon(Icons.add, color: theme.colorScheme.onSurface),
              tooltip: 'Добавить адрес',
              onPressed: _openAddDialog,
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          // Поиск
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              onChanged: _onSearchChanged,
              style: TextStyle(color: theme.colorScheme.onSurface),
              decoration: InputDecoration(
                hintText: 'Поиск по названию...',
                hintStyle: TextStyle(color: theme.colorScheme.onSurface.withAlpha(120)),
                prefixIcon: Icon(Icons.search, color: theme.colorScheme.onSurface.withAlpha(120)),
                filled: true,
                fillColor: theme.colorScheme.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          // Список
          Expanded(child: _buildBody(theme)),
        ],
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator(color: AppTheme.primaryBlue));
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, color: Colors.red, size: 48),
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: theme.colorScheme.onSurface.withAlpha(180))),
            const SizedBox(height: 12),
            TextButton(onPressed: _loadLocations, child: const Text('Повторить')),
          ],
        ),
      );
    }
    if (_locations.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.home_outlined, color: theme.colorScheme.onSurface.withAlpha(80), size: 64),
            const SizedBox(height: 12),
            Text(
              _searchQuery.isNotEmpty ? 'Ничего не найдено' : 'Адресов без котельной нет',
              style: TextStyle(color: theme.colorScheme.onSurface.withAlpha(140), fontSize: 16),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadLocations,
      child: ListView.builder(
        controller: _scrollController,
        itemCount: _locations.length + (_hasMore ? 1 : 0),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemBuilder: (context, index) {
          if (index >= _locations.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.primaryBlue)),
            );
          }
          return _buildLocationTile(_locations[index], theme);
        },
      ),
    );
  }

  Widget _buildLocationTile(SavedLocationResponse loc, ThemeData theme) {
    final isSelected = _selectedIds.contains(loc.id);
    final canDel = loc.canDelete ?? true;
    final accCount = loc.accountsCount ?? 0;
    final tarCount = loc.tariffsCount ?? 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: isSelected
            ? theme.colorScheme.primary.withAlpha(25)
            : theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: ListTile(
        leading: _selectionMode
            ? Checkbox(
                value: isSelected,
                activeColor: AppTheme.primaryBlue,
                onChanged: (_) => _toggleSelection(loc.id),
              )
            : Icon(
                loc.boilerHouseId != null
                    ? Icons.home
                    : (canDel ? Icons.home_outlined : Icons.home),
                color: loc.boilerHouseId != null
                    ? Colors.green
                    : (canDel
                        ? theme.colorScheme.onSurface.withAlpha(120)
                        : Colors.orange),
                size: 28,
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
          'ЛС: $accCount, тарифов: $tarCount',
          style: TextStyle(
            color: theme.colorScheme.onSurface.withAlpha(120),
            fontSize: 12,
          ),
        ),
        trailing: _selectionMode
            ? null
            : PopupMenuButton<String>(
                icon: Icon(Icons.more_vert, color: theme.colorScheme.onSurface.withAlpha(120)),
                color: theme.colorScheme.surface,
                onSelected: (action) {
                  switch (action) {
                    case 'edit':
                      _openEditDialog(loc);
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
                  PopupMenuItem(value: 'edit', child: Text('Изменить', style: TextStyle(color: theme.colorScheme.onSurface))),
                  PopupMenuItem(value: 'delete', child: Text('Удалить', style: TextStyle(color: Colors.red))),
                  PopupMenuItem(value: 'select', child: Text('Выбрать', style: TextStyle(color: theme.colorScheme.onSurface))),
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
