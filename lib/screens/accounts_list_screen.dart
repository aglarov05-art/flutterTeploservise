import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../services/location_service.dart';
import '../services/permission_service.dart';
import '../models/gis_details_models.dart';
import '../services/base_api_service.dart';
import '../services/gis_details_service.dart';
import '../utils/gis_dictionaries.dart';
import 'account_form_screen.dart';
import 'accounts_bulk_screen.dart';
import 'account_gis_screen.dart';
import 'payment_documents_screen.dart';

/// Экран лицевых счетов дома с поиском и навигацией к платежным документам
class AccountsListScreen extends ConsumerStatefulWidget {
  final int locationId;

  const AccountsListScreen({super.key, required this.locationId});

  @override
  ConsumerState<AccountsListScreen> createState() => _AccountsListScreenState();
}

class _AccountsListScreenState extends ConsumerState<AccountsListScreen> {
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _filteredAccounts = [];
  bool _isLoading = true;
  String? _error;
  final _searchController = TextEditingController();
  String _locationName = '';

  /// Отмеченные счета для массовой правки.
  ///
  /// Часть сведений у счетов дома общая — подъезд, тип помещения, тип
  /// лицевого счёта. Открывать ради одного поля сотню карточек никто не
  /// станет, поэтому значения ставятся сразу отмеченным.
  final Set<int> _selected = {};
  bool _selectMode = false;

  /// Подъезды дома — чтобы в массовой правке подъезд ВЫБИРАЛСЯ, а не
  /// вписывался цифрами: портал связывает помещение с листом
  /// «Подъезды» дословно по номеру.
  List<String> _houseEntrances = const [];

  @override
  void initState() {
    super.initState();
    _loadAccounts();
    _loadEntrances();
    _searchController.addListener(_filterAccounts);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Подъезды дома. Ошибку глушим: без списка поле массовой правки
  /// остаётся обычным вводом.
  Future<void> _loadEntrances() async {
    try {
      final items = await ref
          .read(gisDetailsServiceProvider)
          .getEntrances(widget.locationId);
      if (!mounted) return;
      setState(() => _houseEntrances = items
          .map((Entrance e) => e.number.trim())
          .where((n) => n.isNotEmpty)
          .toList());
    } catch (_) {
      // выбора не будет
    }
  }

  Future<void> _loadAccounts() async {
    setState(() { _isLoading = true; _error = null; });
    try {
      final dio = ref.read(dioProvider);
      final response = await dio.get('/accounts/', queryParameters: {
        'location_id': widget.locationId,
        'limit': 10000,
      });

      if (response.statusCode == 200) {
        final data = (response.data as List).cast<Map<String, dynamic>>();
        // Имя дома — из первого счёта
        if (data.isNotEmpty) {
          _locationName = data.first['location_name'] ?? data.first['address'] ?? '';
        }
        setState(() {
          _accounts = data;
          _filteredAccounts = data;
          _isLoading = false;
        });
      }
    } catch (e) {
      setState(() { _error = 'Ошибка: $e'; _isLoading = false; });
    }
  }

  void _filterAccounts() {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) {
      setState(() => _filteredAccounts = _accounts);
      return;
    }
    setState(() {
      _filteredAccounts = _accounts.where((a) {
        final accountNum = (a['account_number'] ?? '').toString().toLowerCase();
        final fio = (a['fio'] ?? '').toString().toLowerCase();
        final address = (a['address'] ?? '').toString().toLowerCase();
        final jku = (a['jku_identifier'] ?? '').toString().toLowerCase();
        // ЕЛС и номер помещения тоже ищутся: по ним оператор сверяется
        // с выгрузками портала, а раньше поиск их не находил.
        final els = (a['gis_els'] ?? '').toString().toLowerCase();
        final premises =
            (a['gis_premises_number'] ?? '').toString().toLowerCase();
        return accountNum.contains(query) || fio.contains(query) ||
               address.contains(query) || jku.contains(query) ||
               els.contains(query) || premises.contains(query);
      }).toList();
    });
  }

  /// Фильтр «что не заполнено» — чем закрывать пробелы перед выгрузкой.
  ///
  /// Главный сценарий массовой правки: найти счета без подъезда (или без
  /// ЕЛС, площади, номера помещения), отметить всё найденное и
  /// проставить значение пачкой. Без фильтра такие счета приходилось
  /// искать глазами по сотне карточек.
  static const _gaps = <String, String>{
    'gis_entrance_number': 'без подъезда',
    'gis_premises_number': 'без номера помещения',
    'gis_els': 'без ЕЛС',
    'jku_identifier': 'без идентификатора ЖКУ',
    'area': 'без площади',
  };

  /// Выбранный фильтр пробелов; null — показывать всё.
  String? _gapFilter;

  bool _isBlank(Map<String, dynamic> account, String field) {
    final value = account[field];
    if (value == null) return true;
    if (value is String) return value.trim().isEmpty;
    if (value is num) return value == 0;
    return false;
  }

  /// Счета после поиска И фильтра пробелов.
  List<Map<String, dynamic>> get _visibleAccounts {
    final filter = _gapFilter;
    if (filter == null) return _filteredAccounts;
    return _filteredAccounts.where((a) => _isBlank(a, filter)).toList();
  }

  void _toggle(int accountId) {
    setState(() {
      if (!_selected.remove(accountId)) _selected.add(accountId);
      // Сняли последний — выходим из режима: пустая панель выбора
      // только мешает.
      if (_selected.isEmpty) _selectMode = false;
    });
  }

  /// Отметить всё, что сейчас в списке.
  ///
  /// Именно НАЙДЕННОЕ, а не все счета дома: поиск — главный способ
  /// выбрать нужную группу («все квартиры с 41 по 80» оператор находит
  /// поиском по адресу).
  void _selectAllFiltered() {
    setState(() {
      final ids = _visibleAccounts
          .map((a) => a['id'] as int?)
          .whereType<int>()
          .toSet();
      if (_selected.containsAll(ids)) {
        _selected.removeAll(ids);
        if (_selected.isEmpty) _selectMode = false;
      } else {
        _selected.addAll(ids);
      }
    });
  }

  /// Массовая простановка одинаковых значений отмеченным счетам.
  ///
  /// Поля — только те, что у счетов дома бывают ОБЩИМИ. Номер ЛС, ФИО и
  /// идентификатор ЖКУ сюда не входят: они у каждого свои, и запись
  /// пачкой испортила бы данные (сервер их тоже не примет).
  Future<void> _bulkFill() async {
    final enabled = <String>{};
    final values = <String, String?>{};
    var onlyEmpty = false;
    Map<String, dynamic>? result;
    var busy = false;
    String? error;

    final fields = <_BulkField>[
      // Подъезд — списком заведённых в доме. Ручной ввод остаётся,
      // пока подъезды не заведены: иначе поле стало бы недоступным.
      _BulkField('gis_entrance_number', 'Подъезд',
          hint: _houseEntrances.isEmpty ? 'подъезды дома не заведены' : null,
          options: _houseEntrances.isEmpty ? null : _houseEntrances),
      _BulkField('gis_premises_type', 'Тип помещения',
          options: gisPremisesTypes),
      _BulkField('gis_premises_characteristic', 'Характеристика помещения',
          options: gisPremisesCharacteristics),
      _BulkField('gis_account_type', 'Тип лицевого счёта',
          options: gisAccountTypes),
      const _BulkField('gis_confirmed', 'Сведения подтверждены поставщиком',
          options: ['Да', 'Нет']),
      const _BulkField('gis_payment_share', 'Доля внесения платы, %',
          hint: '100', number: true),
      const _BulkField('residents_count', 'Количество проживающих',
          number: true),
      const _BulkField('status', 'Статус',
          options: ['Активный', 'Закрыт', 'Приостановлен']),
    ];

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Future<void> send({required bool dryRun}) async {
            final payload = <String, dynamic>{};
            for (final field in fields) {
              if (!enabled.contains(field.key)) continue;
              final raw = (values[field.key] ?? '').trim();
              payload[field.key] = field.encode(raw);
            }
            if (payload.isEmpty) {
              setSheet(() => error = 'Отметьте хотя бы одно поле');
              return;
            }
            setSheet(() {
              busy = true;
              error = null;
              result = null;
            });
            try {
              final response = await ref.read(dioProvider).post(
                    '/accounts/bulk-update',
                    data: {
                      'account_ids': _selected.toList(),
                      'fields': payload,
                      'overwrite': !onlyEmpty,
                      'dry_run': dryRun,
                    },
                    options: Options(
                        receiveTimeout: const Duration(minutes: 5)),
                  );
              setSheet(() =>
                  result = (response.data as Map).cast<String, dynamic>());
              if (!dryRun) {
                await _loadAccounts();
                if (mounted) {
                  setState(() {
                    _selected.clear();
                    _selectMode = false;
                  });
                }
              }
            } catch (e) {
              setSheet(() => error = _bulkError(e));
            } finally {
              setSheet(() => busy = false);
            }
          }

          final cs = Theme.of(ctx).colorScheme;
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.8,
            maxChildSize: 0.95,
            builder: (_, controller) => ListView(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                Text('Заполнить поля у ${_selected.length} счетов',
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(
                  'Отметьте поля, которые нужно проставить. Остальные не '
                  'изменятся.',
                  style: TextStyle(
                      fontSize: 12, color: cs.onSurface.withAlpha(160)),
                ),
                const SizedBox(height: 12),
                for (final field in fields)
                  _bulkFieldRow(field, enabled, values, setSheet),
                CheckboxListTile(
                  value: onlyEmpty,
                  onChanged: (v) => setSheet(() => onlyEmpty = v ?? false),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Только там, где пусто',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    'Счета, где поле уже заполнено, останутся как есть — '
                    'правку руками пачка не затрёт.',
                    style: TextStyle(
                        fontSize: 11, color: cs.onSurface.withAlpha(150)),
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(error!,
                      style: const TextStyle(
                          fontSize: 12.5, color: Colors.red)),
                ],
                if (result != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          result!['dry_run'] == true
                              ? 'Предпросмотр — ничего не сохранено'
                              : 'Готово',
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Изменится счетов: ${result!['updated']}. '
                          'Без изменений: ${result!['kept']}.',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        for (final item
                            in (result!['by_field'] as List? ?? const []))
                          Text('• ${item['field']}: ${item['count']}',
                              style: const TextStyle(fontSize: 11.5)),
                        for (final w
                            in (result!['warnings'] as List? ?? const []))
                          Text('• $w', style: const TextStyle(fontSize: 11.5)),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: busy ? null : () => send(dryRun: true),
                        child: const Text('Проверить'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: busy ? null : () => send(dryRun: false),
                        child: Text(busy ? 'Подождите…' : 'Применить'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _bulkFieldRow(
    _BulkField field,
    Set<String> enabled,
    Map<String, String?> values,
    void Function(void Function()) setSheet,
  ) {
    final on = enabled.contains(field.key);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Checkbox(
            value: on,
            onChanged: (v) => setSheet(() {
              if (v == true) {
                enabled.add(field.key);
              } else {
                enabled.remove(field.key);
              }
            }),
          ),
          Expanded(
            child: field.options == null
                ? TextField(
                    enabled: on,
                    keyboardType: field.number
                        ? const TextInputType.numberWithOptions(decimal: true)
                        : TextInputType.text,
                    decoration: InputDecoration(
                      labelText: field.label,
                      hintText: field.hint,
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (text) => values[field.key] = text,
                  )
                : DropdownButtonFormField<String>(
                    initialValue: values[field.key],
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: field.label,
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      for (final option in field.options!)
                        DropdownMenuItem(value: option, child: Text(option)),
                    ],
                    onChanged: on
                        ? (v) => setSheet(() => values[field.key] = v)
                        : null,
                  ),
          ),
        ],
      ),
    );
  }

  /// Метка поля ГИС: значение или «—», если пусто.
  ///
  /// Пустое показываем тускло, но ПОКАЗЫВАЕМ: иначе непонятно, поле не
  /// заполнено или его вообще не существует.
  Widget _gisChip(String label, String value) {
    final filled = value.trim().isNotEmpty;
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: filled
            ? cs.primary.withValues(alpha: 0.10)
            : cs.onSurface.withAlpha(14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '$label ${filled ? value : '—'}',
        style: TextStyle(
          fontSize: 10.5,
          color: filled ? cs.primary : cs.onSurface.withAlpha(110),
        ),
      ),
    );
  }

  String _bulkError(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data['detail'] != null) {
        final detail = data['detail'];
        if (detail is List) {
          return detail
              .map((x) => x is Map ? '${x['msg'] ?? x}' : '$x')
              .join('; ');
        }
        return '$detail';
      }
      return e.message ?? 'Ошибка сети';
    }
    return '$e';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _selectMode
          ? AppBar(
              leading: IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'Выйти из выбора',
                onPressed: () => setState(() {
                  _selectMode = false;
                  _selected.clear();
                }),
              ),
              title: Text('Выбрано: ${_selected.length}'),
              actions: [
                IconButton(
                  icon: const Icon(Icons.select_all),
                  tooltip: 'Выбрать всё найденное',
                  onPressed: _selectAllFiltered,
                ),
                IconButton(
                  icon: const Icon(Icons.edit_note),
                  tooltip: 'Заполнить поля',
                  onPressed: _selected.isEmpty ? null : _bulkFill,
                ),
              ],
            )
          : AppBar(
              title: Text(
                  _locationName.isNotEmpty ? _locationName : 'Лицевые счета'),
              actions: [
                if (ref
                    .watch(permissionStateProvider)
                    .hasPermission(PermissionKey.accountUpdate))
                  IconButton(
                    icon: const Icon(Icons.checklist),
                    tooltip: 'Выбрать несколько',
                    onPressed: () => setState(() => _selectMode = true),
                  ),
                IconButton(
                    icon: const Icon(Icons.refresh), onPressed: _loadAccounts),
              ],
            ),
      floatingActionButton: _selectMode
          ? null
          : ref.watch(permissionStateProvider).hasPermission(PermissionKey.accountCreate)
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // Массовое создание по номерам квартир: придумывать
                    // номер для каждой квартиры вручную не нужно.
                    FloatingActionButton.small(
                      heroTag: 'bulk',
                      tooltip: 'Создать счета по квартирам',
                      onPressed: _bulkCreate,
                      child: const Icon(Icons.playlist_add),
                    ),
                    const SizedBox(height: 10),
                    FloatingActionButton.extended(
                      heroTag: 'single',
                      onPressed: _createAccount,
                      icon: const Icon(Icons.add),
                      label: const Text('Лицевой счёт'),
                    ),
                  ],
                )
              : null,
      body: Column(
        children: [
          // Поиск
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Поиск по ФИО, Л/С, адресу...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () => _searchController.clear(),
                      )
                    : null,
                filled: true,
                fillColor: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              ),
            ),
          ),
          
          // Пробелы в данных — чипами: по ним и собирается партия для
          // массовой правки.
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final entry in _gaps.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        '${entry.value} · '
                        '${_filteredAccounts.where((a) => _isBlank(a, entry.key)).length}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      selected: _gapFilter == entry.key,
                      onSelected: (on) => setState(
                          () => _gapFilter = on ? entry.key : null),
                    ),
                  ),
              ],
            ),
          ),

          // Счётчик
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _gapFilter == null
                    ? 'Найдено: ${_visibleAccounts.length} из ${_accounts.length}'
                    : 'Не заполнено «${_gaps[_gapFilter]!.replaceFirst('без ', '')}»: '
                        '${_visibleAccounts.length} из ${_filteredAccounts.length}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            ),
          ),

          // Список
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)))
                    : _visibleAccounts.isEmpty
                        ? const Center(child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.search_off, size: 64, color: Colors.grey),
                              SizedBox(height: 12),
                              Text('Лицевые счета не найдены', style: TextStyle(fontSize: 16, color: Colors.grey)),
                            ],
                          ))
                        : RefreshIndicator(
                            onRefresh: _loadAccounts,
                            child: ListView.builder(
                              // Снизу запас под кнопку «Лицевой счёт»:
                              // иначе она накрывает последнюю карточку.
                              padding: const EdgeInsets.fromLTRB(8, 0, 8, 80),
                              itemCount: _visibleAccounts.length + 1,
                              itemBuilder: (context, index) {
                                if (index == 0) return _swipeHint();
                                return _buildAccountCard(
                                    _visibleAccounts[index - 1]);
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }

  /// Карточка со свайпом: влево — удалить, вправо — редактировать.
  ///
  /// Действия показываются только при наличии права: без `account.update`
  /// свайп вправо не сработает, без `account.delete` — влево. Сервер
  /// проверяет права повторно, это лишь чтобы не предлагать недоступное.
  Widget _buildAccountCard(Map<String, dynamic> account) {
    final perms = ref.watch(permissionStateProvider);
    final canEdit = perms.hasPermission(PermissionKey.accountUpdate);
    final canDelete = perms.hasPermission(PermissionKey.accountDelete);
    final accId = account['id'] as int?;

    // В режиме выбора карточка не открывается и не свайпается: нажатие
    // отмечает счёт, иначе выбрать сотню было бы невозможно.
    if (_selectMode) {
      final checked = accId != null && _selected.contains(accId);
      return Row(
        children: [
          Checkbox(
            value: checked,
            onChanged: accId == null ? null : (_) => _toggle(accId),
          ),
          Expanded(
            child: GestureDetector(
              onTap: accId == null ? null : () => _toggle(accId),
              child: AbsorbPointer(child: _buildAccountCardBody(account)),
            ),
          ),
        ],
      );
    }

    final card = GestureDetector(
      // Долгое нажатие — вход в режим выбора: так это работает в
      // списках почты и файлов, отдельной кнопки не нужно.
      onLongPress: accId == null || !canEdit
          ? null
          : () => setState(() {
                _selectMode = true;
                _selected.add(accId);
              }),
      child: _buildAccountCardBody(account),
    );
    if (accId == null || (!canEdit && !canDelete)) return card;

    return Dismissible(
      key: ValueKey('acc_$accId'),
      direction: canEdit && canDelete
          ? DismissDirection.horizontal
          : (canEdit ? DismissDirection.startToEnd : DismissDirection.endToStart),
      background: _swipeBg(
        color: Colors.blue,
        icon: Icons.edit,
        label: 'Редактировать',
        alignment: Alignment.centerLeft,
      ),
      secondaryBackground: _swipeBg(
        color: Colors.red,
        icon: Icons.delete,
        label: 'Удалить',
        alignment: Alignment.centerRight,
      ),
      // confirmDismiss, а не onDismissed: карточка не должна исчезать до
      // подтверждения — правка её вообще не удаляет из списка.
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          await _editAccount(account);
          return false;
        }
        return _confirmDelete(account);
      },
      child: card,
    );
  }

  /// Подсказка про свайп: без неё о жесте никто не узнает.
  /// Показывается только если действия реально доступны по правам.
  Widget _swipeHint() {
    final perms = ref.watch(permissionStateProvider);
    final canEdit = perms.hasPermission(PermissionKey.accountUpdate);
    final canDelete = perms.hasPermission(PermissionKey.accountDelete);
    if (!canEdit && !canDelete) return const SizedBox.shrink();

    final parts = [
      if (canEdit) 'вправо — редактировать',
      if (canDelete) 'влево — удалить',
    ];
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
      child: Row(
        children: [
          Icon(Icons.swipe, size: 14, color: cs.onSurface.withAlpha(120)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Свайп по карточке: ${parts.join(', ')}',
              style: TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _swipeBg({
    required Color color,
    required IconData icon,
    required String label,
    required Alignment alignment,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: alignment,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 20),
          const SizedBox(width: 8),
          Text(label,
              style: const TextStyle(
                  color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildAccountCardBody(Map<String, dynamic> account) {
    final accountNumber = account['account_number'] ?? '-';
    final fio = account['fio'] ?? 'Без имени';
    final address = account['address'] ?? '';
    final area = (account['area'] as num?)?.toDouble();
    final jku = account['jku_identifier'] ?? '';
    final cadastral = account['cadastral_number'] ?? '';
    final accountId = account['id'] as int?;
    final resident = account['resident'] as Map<String, dynamic>?;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          if (accountId != null) {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => PaymentDocumentsScreen(
                  accountId: accountId,
                  accountNumber: accountNumber,
                  fio: fio,
                ),
              ),
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              // Иконка
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.receipt_long, color: Colors.blue.shade700, size: 22),
              ),
              const SizedBox(width: 12),
              // Инфо
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(fio, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14), overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text(
                      'Л/С: $accountNumber${jku.isNotEmpty ? '  •  ЖКУ: $jku' : ''}',
                      style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (address.isNotEmpty || area != null)
                      Text(
                        '${address.isNotEmpty ? address : ''}${area != null ? '  •  ${area.toStringAsFixed(1)} м²' : ''}',
                        style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                        overflow: TextOverflow.ellipsis,
                      ),
                    // Подъезд, помещение и ЕЛС — прямо в карточке: по
                    // ним видно, что ещё не заполнено перед выгрузкой в
                    // портал. Раньше это приходилось открывать по
                    // одному счёту.
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _gisChip(
                            'подъезд',
                            (account['gis_entrance_number'] ?? '').toString(),
                          ),
                          _gisChip(
                            'пом.',
                            (account['gis_premises_number'] ?? '').toString(),
                          ),
                          _gisChip(
                            'ЕЛС',
                            (account['gis_els'] ?? '').toString(),
                          ),
                        ],
                      ),
                    ),
                    if (cadastral.isNotEmpty)
                      Text(
                        'Кадастр: $cadastral',
                        style: TextStyle(fontSize: 11, color: Colors.teal.shade600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 4),
                    // Жилец
                    if (resident != null) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: (resident['is_blocked'] == true) ? Colors.red.shade50 : Colors.green.shade50,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              resident['is_blocked'] == true ? Icons.person_off : Icons.person,
                              size: 12,
                              color: resident['is_blocked'] == true ? Colors.red : Colors.green.shade700,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                '${resident['full_name'] ?? resident['username'] ?? 'Жилец'}${resident['phone_number'] != null && resident['phone_number'].toString().isNotEmpty ? '  📱${resident['phone_number']}' : ''}',
                                style: TextStyle(fontSize: 10, color: resident['is_blocked'] == true ? Colors.red : Colors.green.shade700),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.person_outline, size: 12, color: Colors.orange.shade700),
                            const SizedBox(width: 4),
                            Text('Нет жильца', style: TextStyle(fontSize: 10, color: Colors.orange.shade700)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              // Правка данных ГИС ЖКХ по этому лицевому счёту: ЕЛС, СНИЛС,
              // площади и прочее из шаблона импорта ЛС.
              IconButton(
                icon: const Icon(Icons.account_balance_outlined,
                    size: 18, color: Colors.teal),
                tooltip: 'Данные ГИС ЖКХ',
                onPressed: () => _openGis(account),
              ),
              const Icon(Icons.chevron_right, color: Colors.grey, size: 20),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editAccount(Map<String, dynamic> account) async {
    try {
      final model = AccountResponse.fromJson(account);
      final changed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => AccountFormScreen(
            account: model,
            locationId: widget.locationId,
            locationName: _locationName,
          ),
        ),
      );
      if (changed == true) await _loadAccounts();
    } catch (e) {
      _toast('Не удалось открыть счёт: $e', Colors.red);
    }
  }

  Future<void> _bulkCreate() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AccountsBulkScreen(
          locationId: widget.locationId,
          locationName: _locationName,
        ),
      ),
    );
    // Экран генерации не возвращает true, но счета могли появиться —
    // перечитываем список всегда.
    if (mounted) await _loadAccounts();
    if (changed == true && mounted) await _loadAccounts();
  }

  Future<void> _createAccount() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AccountFormScreen(
          locationId: widget.locationId,
          locationName: _locationName,
        ),
      ),
    );
    if (changed == true) await _loadAccounts();
  }

  /// Удаление с подтверждением: вместе со счётом уходят его платёжные
  /// документы и история операций, восстановить это из интерфейса нельзя.
  Future<bool> _confirmDelete(Map<String, dynamic> account) async {
    final number = account['account_number'] ?? '—';
    final fio = account['fio'] ?? 'без имени';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить лицевой счёт?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$number · $fio'),
            const SizedBox(height: 10),
            const Text(
              'Вместе со счётом удалятся его начисления и история операций '
              'кассира. Отменить это из приложения нельзя.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return false;

    final id = account['id'] as int?;
    if (id == null) return false;

    try {
      await ref.read(locationServiceProvider).deleteAccount(id);
      _toast('Лицевой счёт удалён', Colors.green);
      await _loadAccounts();
      // false: список уже перезагружен, Dismissible не должен сам убирать
      // карточку — иначе индексы разъедутся с новыми данными.
      return false;
    } catch (e) {
      _toast(_deleteErrorText(e), Colors.red);
      return false;
    }
  }

  String _deleteErrorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      String? detail;
      if (data is Map) detail = data['detail']?.toString();
      if (detail != null && detail.startsWith('permission_denied')) {
        return 'Нет права на удаление лицевых счетов';
      }
      return detail ?? e.message ?? 'Ошибка сети';
    }
    return 'Не удалось удалить: $e';
  }

  void _toast(String text, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: color),
    );
  }

  /// Экран правит поля ГИС, поэтому ему нужна типизированная модель.
  /// Список приходит сырыми Map, собираем AccountResponse из той же JSON.
  Future<void> _openGis(Map<String, dynamic> account) async {
    try {
      final model = AccountResponse.fromJson(account);
      final changed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(builder: (_) => AccountGisScreen(account: model)),
      );
      if (changed == true) await _loadAccounts();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось открыть данные ГИС: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }
}


/// Поле массовой правки: что показать и как отдать серверу.
class _BulkField {
  final String key;
  final String label;
  final String? hint;
  final bool number;

  /// Значения справочника; null — свободный ввод.
  final List<String>? options;

  const _BulkField(
    this.key,
    this.label, {
    this.hint,
    this.number = false,
    this.options,
  });

  /// Значение в том виде, в котором его ждёт схема сервера.
  ///
  /// Пустое поле — это ОЧИСТКА: «не менять» задаётся снятой галочкой, а
  /// не пустым значением, иначе очистить поле пачкой было бы нельзя.
  dynamic encode(String raw) {
    if (raw.isEmpty) return null;
    if (raw == 'Да') return true;
    if (raw == 'Нет') return false;
    if (number) {
      final normalized = raw.replaceAll(',', '.');
      return key.endsWith('_count')
          ? int.tryParse(normalized)
          : double.tryParse(normalized);
    }
    return raw;
  }
}
