import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/boiler_house_models.dart';
import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../providers/map_providers.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/directory_search.dart';
import '../widgets/offline_guard.dart';
import 'account_details_screen.dart';
import 'account_dossier_360_screen.dart';
import 'accountant_help_screen.dart';
import 'action_log_list_screen.dart';
import 'incident_detail_screen.dart';
import 'incident_list_screen.dart';
import 'incident_reports_screen.dart';
import 'meters/meter_detail_screen.dart';
import 'payment_documents_screen.dart';
import 'profile_screen.dart';
import 'settings/settings_catalog.dart';
import 'settings_screen.dart';

typedef _Open = void Function(BuildContext host);

/// Called after the result sheet (or report) pops. The route underneath
/// may still be a form, and starting a second editor would erase its draft.
bool canUseMapFromPalette(BuildContext mapContext, {required bool editing}) {
  if (!mapContext.mounted) return false;
  final visible = ModalRoute.of(mapContext)?.isCurrent == true;
  if (visible && !editing) return true;
  ScaffoldMessenger.of(mapContext).showSnackBar(
    SnackBar(
      content: Text(
        visible
            ? 'Сначала завершите редактирование на карте.'
            : 'Вернитесь на карту и повторите действие через быстрый поиск.',
      ),
    ),
  );
  return false;
}

/// The map remains mounted below other routes. Push on its navigator so
/// returning to the previous form preserves drafts and scroll position.
Future<void> showOperatorPalette(
  BuildContext context,
  WidgetRef ref, {
  required ValueChanged<SavedLocationResponse> onHouse,
  required ValueChanged<BoilerHouseResponse> onBoiler,
  required ValueChanged<int> onFocusSegment,
}) async {
  final session = TenantService.sessionGeneration;
  final identity = ref.read(offlineIdentityProvider);
  final rights = ref.read(permissionStateProvider);
  final function = ref.read(currentOrganizationFunctionProvider);
  final open = await showDialog<_Open>(
    context: context,
    routeSettings: const RouteSettings(name: '/commands'),
    builder: (_) => Consumer(
      builder: (context, ref, _) {
        if (ref.watch(tenantSessionProvider) != session ||
            ref.watch(offlineIdentityProvider) != identity ||
            ref.watch(permissionStateProvider) != rights ||
            ref.watch(currentOrganizationFunctionProvider) != function) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
              Navigator.of(context).pop();
            }
          });
          return const SizedBox.shrink();
        }
        return SettingsScreen(
          catalogBuilder: (categories) => _Palette(
            categories: categories,
            rights: rights,
            hasRso: function.hasRso,
            onHouse: onHouse,
            onBoiler: onBoiler,
            onFocusSegment: onFocusSegment,
          ),
        );
      },
    ),
  );
  if (open != null &&
      context.mounted &&
      TenantService.sessionGeneration == session &&
      ref.read(offlineIdentityProvider) == identity &&
      ref.read(permissionStateProvider) == rights &&
      ref.read(currentOrganizationFunctionProvider) == function) {
    open(context);
  }
}

class _Result {
  const _Result(this.title, this.subtitle, this.icon, this.open);
  _Result.page(String title, String subtitle, IconData icon, Widget page)
    : this(title, subtitle, icon, (host) {
        Navigator.of(host).push(MaterialPageRoute(builder: (_) => page));
      });

  final String title;
  final String subtitle;
  final IconData icon;
  final _Open open;
}

class _Palette extends ConsumerStatefulWidget {
  const _Palette({
    required this.categories,
    required this.rights,
    required this.hasRso,
    required this.onHouse,
    required this.onBoiler,
    required this.onFocusSegment,
  });

  final List<SettingsCategory> categories;
  final PermissionSnapshot rights;
  final bool hasRso;
  final ValueChanged<SavedLocationResponse> onHouse;
  final ValueChanged<BoilerHouseResponse> onBoiler;
  final ValueChanged<int> onFocusSegment;

  @override
  ConsumerState<_Palette> createState() => _PaletteState();
}

class _PaletteState extends ConsumerState<_Palette> {
  final _list = ScrollController();
  late final _focus = FocusNode(onKeyEvent: _handleKey);
  final _results = <_Result>[];
  final _missing = <String>[];
  int _selected = 0;
  int _pending = 0;
  Timer? _timer;
  CancelToken? _token;

  @override
  void initState() {
    super.initState();
    _results.addAll(_menu(''));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _token?.cancel();
    _focus.dispose();
    _list.dispose();
    super.dispose();
  }

  Iterable<_Result> _menu(String query) sync* {
    bool matches(String title) =>
        query.isEmpty || normalizeSettingsQuery(title).contains(query);
    if (matches('Настройки')) {
      yield _Result.page(
        'Настройки',
        'Все разделы',
        Icons.settings_outlined,
        const SettingsScreen(),
      );
    }
    if (matches('Журнал действий код запроса поддержка') &&
        widget.rights.hasPermission(PermissionKey.actionLogRead)) {
      yield _Result.page(
        'Журнал действий',
        'Поиск по коду запроса',
        Icons.assignment_outlined,
        const ActionLogListScreen(),
      );
    }
    if (matches('Журнал инцидентов аварии обращения ГИС') &&
        widget.rights.hasPermission(PermissionKey.incidentRead)) {
      yield _Result.page(
        'Журнал инцидентов',
        'Заявки и аварии',
        Icons.article_outlined,
        const IncidentListScreen(),
      );
    }
    if (matches('Профиль')) {
      yield _Result.page(
        'Профиль',
        'Учётная запись',
        Icons.person_outline,
        const ProfileScreen(),
      );
    }
    if (matches('Отчёты по инцидентам') &&
        widget.rights.hasPermission(PermissionKey.reportRead)) {
      yield _Result.page(
        'Отчёты по инцидентам',
        'Отчёты',
        Icons.assessment_outlined,
        OfflineGuard(
          feature: 'Отчёты по инцидентам',
          child: IncidentReportsScreen(onFocusSegment: widget.onFocusSegment),
        ),
      );
    }
    for (final category in widget.categories) {
      if (matches(category.title)) {
        yield _Result.page(
          category.title,
          category.shortSummary,
          category.icon,
          SettingsScreen(standaloneCategoryId: category.id),
        );
      }
    }
    for (final match in searchSettingsCatalog(widget.categories, query)) {
      final entry = match.entry;
      if (entry.isDestructive) continue;
      // For switches and service actions, navigate to the section.
      // Never execute onTap from a text match.
      yield _Result.page(
        entry.title,
        match.breadcrumb,
        entry.icon,
        entry.page ??
            (entry.id == 'accountant_help'
                ? const AccountantHelpScreen()
                : SettingsScreen(
                    standaloneCategoryId: match.category.id,
                    highlightedEntryId: entry.id,
                  )),
      );
    }
  }

  _Result _house(SavedLocationResponse house) => _Result(
    house.name,
    'Дом',
    Icons.home_work_outlined,
    (_) => widget.onHouse(house),
  );

  Iterable<_Result> _local(String query, MapDataState data) sync* {
    final can = widget.rights.hasPermission;
    if (can(PermissionKey.incidentRead)) {
      final exact = int.tryParse(query.replaceFirst(RegExp(r'^№\s*'), ''));
      bool matches(String? text) =>
          text?.toLowerCase().replaceAll('ё', 'е').contains(query) == true;
      final incidents = data.incidents.where(
        (i) => widget.hasRso || !isBoilerOnlyIncident(i),
      );
      for (final i in [
        if (exact != null) ...incidents.where((i) => i.id == exact),
        ...incidents
            .where(
              (i) =>
                  i.id != exact &&
                  (matches(i.title) ||
                      matches(i.gisAppealNumber) ||
                      matches(i.gisAddress) ||
                      matches(i.description)),
            )
            .take(6),
      ]) {
        yield _Result.page(
          '№${i.id} · ${i.title ?? i.gisAppealNumber ?? "Инцидент"}',
          i.journalStatusTitle ?? 'Инцидент',
          Icons.warning_amber_rounded,
          IncidentDetailScreen(incidentId: i.id),
        );
      }
    }
    if (widget.hasRso && can(PermissionKey.boilerHouseRead)) {
      final found = data.boilerHouses.where(
        (b) =>
            '${b.id}' == query ||
            normalizeSettingsQuery(
              '${b.address} ${b.siteNumber ?? ""}',
            ).contains(query),
      );
      for (final b in found.take(6)) {
        yield _Result(
          b.address,
          'Котельная №${b.id}',
          Icons.whatshot_outlined,
          (_) => widget.onBoiler(b),
        );
      }
    }
    if (can(PermissionKey.savedLocationRead) && data.directory == null) {
      for (final house in AddressSearchQuery(
        query,
      ).houses(data.locations).take(6)) {
        yield _house(house);
      }
    }
  }

  Iterable<_Result> _accounts(Map row) sync* {
    final id = row['id'] as int;
    final number = row['account_number']?.toString() ?? '#$id';
    final fio = row['fio']?.toString();
    final address = accountAddress(
      row['location_name']?.toString(),
      row['address']?.toString(),
    );
    final description = [?fio, if (address.isNotEmpty) address].join(' · ');
    final title = 'ЛС $number';
    yield _Result.page(
      '$title · Касса',
      description,
      Icons.point_of_sale,
      PaymentDocumentsScreen(accountId: id, accountNumber: number, fio: fio),
    );
    if (id > 0) {
      yield _Result.page(
        '$title · Карточка',
        description,
        Icons.badge_outlined,
        AccountDetailsScreen(
          accountId: id,
          accountTitle: title,
          premisesType: row['premises_type']?.toString(),
        ),
      );
      yield _Result.page(
        '$title · Досье 360°',
        description,
        Icons.person_search_outlined,
        AccountDossier360Screen(accountId: id, accountTitle: title),
      );
    }
  }

  void _search(String raw) {
    _timer?.cancel();
    _token?.cancel();
    final query = normalizeSettingsQuery(raw);
    if (_list.hasClients) _list.jumpTo(0);
    setState(() {
      _selected = 0;
      _missing.clear();
      _pending = 0;
      _results
        ..clear()
        ..addAll(_menu(query));
      if (query.isEmpty) return;
      final token = _token = CancelToken();
      _pending = 1;
      _timer = Timer(const Duration(milliseconds: 220), () {
        if (!mounted ||
            token.isCancelled ||
            ModalRoute.isCurrentOf(context) != true) {
          return;
        }
        final can = widget.rights.hasPermission;
        final data = ref.read(mapDataProvider);
        setState(() {
          _results.addAll(_local(query, data));
          _pending = 0;
          if (can(PermissionKey.accountRead)) {
            _lookup(token, 'ЛС', '/accounts/', {
              'search': raw.trim(),
            }, _accounts);
          }
          if (can(PermissionKey.savedLocationRead) &&
              (data.directory != null || data.locations.isEmpty)) {
            // Large map caches omit houses without coordinates.
            _lookup(
              token,
              'дома',
              '/locations/',
              {'q': raw.trim(), 'off_balance': 'exclude'},
              (row) => [
                _house(
                  SavedLocationResponse.fromJson(
                    Map<String, dynamic>.from(row),
                  ),
                ),
              ],
            );
          }
          if (can(PermissionKey.meterRead)) {
            _lookup(
              token,
              'ПУ',
              '/meters/',
              {'q': raw.trim()},
              (row) => [
                _Result.page(
                  'ПУ № ${row['serial_number']}',
                  row['location_name']?.toString() ?? 'Прибор учёта',
                  Icons.speed,
                  MeterDetailScreen(meterId: row['id'] as int),
                ),
              ],
            );
          }
        });
      });
    });
  }

  /// Independent sources append results. A slow server must never move
  /// keyboard selection onto a different row or replace a newer query.
  Future<void> _lookup(
    CancelToken token,
    String name,
    String path,
    Map<String, dynamic> filter,
    Iterable<_Result> Function(Map) parse,
  ) async {
    _pending++;
    try {
      final response = await ref
          .read(dioProvider)
          .get(
            path,
            queryParameters: {...filter, 'limit': 6},
            cancelToken: token,
          );
      if (!mounted || token.isCancelled) return;
      final data = response.data;
      final rows = (data is Map ? data['items'] : data) as List;
      final hits = rows.whereType<Map>().take(6).expand(parse).toList();
      setState(() => _results.addAll(hits));
    } catch (_) {
      if (mounted && !token.isCancelled) setState(() => _missing.add(name));
    } finally {
      if (mounted && !token.isCancelled) setState(() => _pending--);
    }
  }

  double get _extent => 30 + MediaQuery.textScalerOf(context).scale(38);

  void _choose(int index) {
    if (index >= _results.length || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    Navigator.of(context).pop(_results[index].open);
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) Navigator.maybePop(context);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _choose(_selected);
    } else if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      if (_results.isNotEmpty) {
        setState(
          () => _selected =
              (_selected + (key == LogicalKeyboardKey.arrowUp ? -1 : 1)) %
              _results.length,
        );
        if (_list.hasClients) {
          final position = _list.position;
          final start = _selected * _extent;
          final end = start + _extent - position.viewportDimension;
          if (start < position.pixels || end > position.pixels) {
            _list.jumpTo(
              (start < position.pixels ? start : end).clamp(
                0,
                position.maxScrollExtent,
              ),
            );
          }
        }
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      clipBehavior: Clip.antiAlias,
      constraints: const BoxConstraints(maxWidth: 620, maxHeight: 540),
      child: LayoutBuilder(
        builder: (context, box) => Column(
          children: [
            TextField(
              key: const Key('operator_search'),
              autofocus: true,
              focusNode: _focus,
              onChanged: _search,
              onSubmitted: (_) => _choose(_selected),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                border: InputBorder.none,
                hintText: 'Раздел, ЛС, адрес, ПУ, инцидент',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: 'Закрыть (Esc)',
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.close),
                ),
              ),
            ),
            if (_pending > 0)
              const LinearProgressIndicator(minHeight: 2)
            else
              const Divider(height: 2),
            if (_missing.isNotEmpty && box.maxHeight > 160)
              Text(
                'Недоступны · ${_missing.join(", ")}',
                style: TextStyle(color: colors.error),
              ),
            Expanded(
              child: _results.isEmpty
                  ? Center(
                      child: Text(_pending > 0 ? 'Поиск…' : 'Совпадений нет'),
                    )
                  : ListView.builder(
                      controller: _list,
                      itemExtent: _extent,
                      itemCount: _results.length,
                      itemBuilder: (_, i) {
                        final item = _results[i];
                        return Semantics(
                          selected: i == _selected,
                          liveRegion: i == _selected,
                          child: ListTile(
                            selected: i == _selected,
                            selectedTileColor: colors.secondaryContainer,
                            selectedColor: colors.onSecondaryContainer,
                            leading: Icon(item.icon),
                            title: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              item.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => _choose(i),
                          ),
                        );
                      },
                    ),
            ),
            if (box.maxHeight > 280 && box.maxWidth >= 420) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'Ctrl / ⌘ + K или /   ·   ↑ ↓ выбор   ·   Enter открыть   ·   Esc закрыть\n'
                  'Ctrl / ⌘ + Enter — провести в кассе или сохранить ведомость',
                  style: Theme.of(context).textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
