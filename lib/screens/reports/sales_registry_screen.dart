import 'dart:async';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../database/offline_identity.dart';
import '../../models/permission_key.dart';
import '../../providers/connectivity_provider.dart';
import '../../services/permission_service.dart';
import '../../services/pulse_query_export.dart';
import '../../services/sales_registry_service.dart';
import '../../services/tenant_service.dart';
import '../../utils/compact_house_address.dart';
import '../../utils/safe_filename.dart';
import '../../utils/web_download.dart';
import '../../widgets/ios_ui.dart';

class SalesRegistryScreen extends ConsumerStatefulWidget {
  const SalesRegistryScreen({super.key});
  static const title = 'Загруженные реестры';

  static bool allowed(PermissionSnapshot rights) =>
      rights.isLoaded &&
      rights.hasReportAccess &&
      rights.hasPermission(PermissionKey.savedLocationRead);

  static String subtitle(PermissionSnapshot rights) {
    final objects = rights.hasPermission(PermissionKey.accountRead)
        ? 'Дома и помещения'
        : 'Дома';
    return '$objects по источникам загрузки';
  }

  @override
  ConsumerState<SalesRegistryScreen> createState() =>
      _SalesRegistryScreenState();
}

class _SalesRegistryScreenState extends ConsumerState<SalesRegistryScreen> {
  final _session = TenantService.sessionGeneration;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  final _count = NumberFormat.decimalPattern('ru');
  static const _size = SalesRegistryService.pageSize;
  List<RegistrySource>? _sources;
  RegistrySource? _source;
  SalesEntity _entity = SalesEntity.houses;
  SalesScope _scope = SalesScope.all;
  SalesPage? _page;
  int _offset = 0;
  CancelToken? _request;
  Timer? _timer;
  bool _expired = false;
  QueryFile? _exporting;
  String? _error;
  String? _notice;

  SalesFilter get _filter => SalesFilter(
    sourceId: _source!.id,
    entity: _entity,
    scope: _scope,
    search: _search.text,
  );

  bool _readable(PermissionSnapshot p) =>
      SalesRegistryScreen.allowed(p) &&
      (_entity == SalesEntity.houses ||
          p.hasPermission(PermissionKey.accountRead));

  bool _canExport(PermissionSnapshot p) =>
      _readable(p) &&
      p.hasPermission(PermissionKey.dataExport) &&
      (_entity == SalesEntity.houses ||
          p.hasPermission(PermissionKey.accountExport));

  @override
  void initState() {
    super.initState();
    ref.listenManual(tenantSessionProvider, (_, _) => _expire());
    ref.listenManual(currentOrganizationProvider, (_, _) => _expire());
    ref.listenManual(offlineIdentityProvider, (_, _) => _expire());
    ref.listenManual(salesRegistryServiceProvider, (_, _) => _expire());
    ref.listenManual(permissionStateProvider, (previous, next) {
      if (!_readable(next) ||
          previous?.version != next.version ||
          !mapEquals(previous?.permissions, next.permissions)) {
        _expire();
      }
    });
    ref.listenManual(isOfflineProvider, (_, offline) {
      if (offline) {
        setState(_clearSources);
      } else {
        _refresh();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  void _cancel() {
    _timer?.cancel();
    _request?.cancel();
    _request = null;
    _exporting = null;
  }

  void _reset() {
    _cancel();
    _error = _notice = null;
    _page = null;
  }

  void _clearSources() {
    _reset();
    _source = null;
    _sources = null;
  }

  void _expire() {
    if (!mounted || _expired) return;
    setState(() {
      _expired = true;
      _clearSources();
      _search.clear();
    });
  }

  @override
  void dispose() {
    _cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _active =>
      mounted &&
      !_expired &&
      TenantService.sessionGeneration == _session &&
      ref.read(currentOrganizationProvider) != null &&
      !ref.read(isOfflineProvider) &&
      _readable(ref.read(permissionStateProvider));

  bool _current(CancelToken token) =>
      _request == token && !token.isCancelled && _active;

  Future<void> _refresh() async {
    if (!_active) return;
    final previous = _source?.id;
    final token = CancelToken();
    setState(() {
      _clearSources();
      _request = token;
    });
    try {
      final sources = await ref
          .read(salesRegistryServiceProvider)
          .sources(token);
      if (!_current(token)) return;
      final unitsAllowed = ref
          .read(permissionStateProvider)
          .hasPermission(PermissionKey.accountRead);
      final visible = sources
          .where((s) => s.houses > 0 || (unitsAllowed && (s.premises ?? 0) > 0))
          .toList();
      if (visible.isEmpty) {
        setState(() => _sources = const []);
        return;
      }
      _sources = visible;
      final selected = visible.firstWhere(
        (s) => s.id == previous,
        orElse: () => visible.first,
      );
      _select(selected, refresh: selected.id == previous);
    } catch (error) {
      _failed(error, token);
    }
  }

  void _select(RegistrySource source, {bool refresh = false}) {
    if (!_active) return;
    _source = source;
    final keep =
        refresh &&
        (_entity == SalesEntity.houses
            ? source.houses > 0
            : (source.premises ?? 0) > 0);
    if (!keep) {
      _entity = source.houses > 0 ? SalesEntity.houses : SalesEntity.premises;
      _scope = SalesScope.all;
      _search.clear();
    }
    if (!source.hasMissing(_entity)) _scope = SalesScope.all;
    _load(offset: keep ? _offset : 0);
  }

  void _load({int offset = 0, bool debounce = false}) {
    if (!_active || _source == null) return;
    if (_scroll.hasClients && _scroll.offset > 0) _scroll.jumpTo(0);
    final token = CancelToken();
    setState(() {
      _reset();
      _offset = offset;
      _request = token;
    });
    if (debounce) {
      _timer = Timer(const Duration(milliseconds: 330), () => _fetch(token));
    } else {
      _fetch(token);
    }
  }

  String _failure(Object error) {
    if (error is DioException) {
      return switch (error.response?.statusCode) {
        401 || 403 => 'Доступ изменился. Откройте отчёт заново.',
        404 => 'Реестр недоступен. Обновите список источников.',
        422 => 'Уточните запрос и попробуйте ещё раз.',
        429 => 'Слишком много запросов. Повторите через минуту.',
        _ => 'Не удалось получить данные. Проверьте соединение и повторите.',
      };
    }
    return 'Сервер не вернул данные в ожидаемом формате.';
  }

  void _failed(Object error, CancelToken token) {
    if (!_current(token)) return;
    if (error is DioException &&
        const [401, 403].contains(error.response?.statusCode)) {
      _expire();
      return;
    }
    setState(() {
      if (_page == null) {
        _error = _failure(error);
      } else {
        _notice = _failure(error);
      }
    });
  }

  Future<void> _fetch(CancelToken token) async {
    if (!_current(token)) return;
    try {
      final result = await ref
          .read(salesRegistryServiceProvider)
          .read(_filter, _offset, token);
      if (!_current(token)) return;
      if (_offset > 0 && result.rows.isEmpty) {
        _load();
        return;
      }
      setState(() => _page = result);
    } catch (error) {
      _failed(error, token);
    }
  }

  Future<void> _download(QueryFile format) async {
    if (!_active ||
        !_canExport(ref.read(permissionStateProvider)) ||
        _exporting != null ||
        (_page?.total ?? 0) == 0) {
      return;
    }
    final token = CancelToken();
    final selected = _filter;
    final source = _source!;
    setState(() {
      _request = token;
      _exporting = format;
      _notice = null;
    });
    var saving = false;
    try {
      final bytes = await ref
          .read(salesRegistryServiceProvider)
          .download(selected, format, token);
      if (!mounted ||
          !_current(token) ||
          !_canExport(ref.read(permissionStateProvider)) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final label = selected.entity == SalesEntity.houses
          ? 'Дома'
          : 'Помещения';
      final scope = selected.scope == SalesScope.missing
          ? 'Нет_в_ГИС_ЖКХ'
          : 'Все';
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final prefix = safeFileName(
        String.fromCharCodes(source.name.runes.take(42)),
        fallback: 'Реестр',
      );
      final name = '${prefix}_${label}_${scope}_$date.${format.name}';
      saving = true;
      if (kIsWeb) {
        await triggerWebDownload(bytes, name, mimeType: format.mimeType);
        if (_current(token)) _notice = 'Файл передан браузеру.';
      } else {
        final saved = await FilePicker.saveFile(
          dialogTitle: 'Сохранить реестр',
          fileName: name,
          type: FileType.custom,
          allowedExtensions: [format.name],
          bytes: bytes,
        );
        if (saved != null && _current(token)) _notice = 'Файл сохранён.';
      }
    } catch (error) {
      if (saving && _current(token)) {
        _notice = 'Не удалось сохранить файл.';
      } else {
        _failed(error, token);
      }
    } finally {
      if (_current(token)) setState(_cancel);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rights = ref.watch(permissionStateProvider);
    final blocked =
        _expired ||
        !_readable(rights) ||
        ref.watch(currentOrganizationProvider) == null;
    final offline = ref.watch(isOfflineProvider);
    final page = _page;
    final rows = page?.rows ?? const <SalesRow>[];
    return Scaffold(
      appBar: AppBar(
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(SalesRegistryScreen.title),
        ),
        actions: [
          if (!blocked && !offline)
            IconButton(
              tooltip: 'Обновить',
              onPressed: _exporting == null ? _refresh : null,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: blocked || offline
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      blocked
                          ? 'Доступ изменился. Откройте отчёт заново.'
                          : 'Для просмотра отчёта нужно подключение к сети.',
                      textAlign: TextAlign.center,
                    ),
                  )
                : _source == null
                ? _catalogState()
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: rows.length + 2,
                    itemBuilder: (context, index) {
                      if (index == 0) return _controls(rights);
                      if (index > rows.length) return _footer();
                      final row = rows[index - 1];
                      return _SalesTile(
                        key: ValueKey((_source!.id, _entity, row.id)),
                        row: row,
                        premise: _entity == SalesEntity.premises,
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }

  Widget _catalogState() {
    if (_sources == null && _error == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _error == null
                ? Icons.folder_open_rounded
                : Icons.cloud_off_outlined,
            size: 40,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(height: 12),
          Text(
            _error ?? 'Нет доступных реестров',
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          if (_error == null) ...[
            const SizedBox(height: 8),
            const Text(
              'После загрузки домов или помещений в Центре импорта здесь появятся доступные вам реестры.',
              textAlign: TextAlign.center,
            ),
          ] else
            TextButton(onPressed: _refresh, child: const Text('Повторить')),
        ],
      ),
    );
  }

  Widget _sourcePicker(RegistrySource current, bool unitsAllowed) {
    final sources = _sources!;
    final colors = Theme.of(context).colorScheme;
    Widget counts(RegistrySource s) => Text(
      [
        if (s.houses > 0) 'Домов ${_count.format(s.houses)}',
        if (unitsAllowed && s.premises != null)
          'Помещений ${_count.format(s.premises)}',
      ].join(' · '),
      style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
    );
    final title = Text(
      current.name,
      style: const TextStyle(fontWeight: FontWeight.w600),
    );
    final icon = Icon(Icons.folder_outlined, color: colors.primary);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: colors.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      child: sources.length == 1
          ? ListTile(leading: icon, title: title, subtitle: counts(current))
          : ExpansionTile(
              key: ValueKey(current.id),
              leading: icon,
              title: title,
              subtitle: counts(current),
              shape: const Border(),
              collapsedShape: const Border(),
              children: [
                const Divider(height: 1),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: ListView.builder(
                    primary: false,
                    shrinkWrap: true,
                    itemCount: sources.length,
                    itemBuilder: (_, i) {
                      final source = sources[i];
                      final selected = source.id == current.id;
                      return ListTile(
                        selected: selected,
                        title: Text(source.name),
                        subtitle: counts(source),
                        trailing: selected
                            ? const Icon(Icons.check_rounded)
                            : null,
                        onTap: selected ? null : () => _select(source),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }

  Widget _controls(PermissionSnapshot rights) {
    final colors = Theme.of(context).colorScheme;
    final source = _source!;
    final page = _page;
    final busy = _exporting != null;
    final unitsAllowed = rights.hasPermission(PermissionKey.accountRead);
    final switchEntity =
        unitsAllowed && source.houses > 0 && (source.premises ?? 0) > 0;
    final switchScope = source.hasMissing(_entity);
    final entity = IosSegmentedControl<SalesEntity>(
      segments: const {
        SalesEntity.houses: 'Дома',
        SalesEntity.premises: 'Помещения',
      },
      selected: _entity,
      onChanged: (value) {
        if (_entity == value) return;
        _entity = value;
        if (!source.hasMissing(value)) _scope = SalesScope.all;
        _load();
      },
    );
    final scope = IosSegmentedControl<SalesScope>(
      segments: const {
        SalesScope.all: 'Все записи',
        SalesScope.missing: 'Нет в ГИС ЖКХ',
      },
      selected: _scope,
      onChanged: (value) {
        if (_scope == value) return;
        _scope = value;
        _load();
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sourcePicker(source, unitsAllowed),
        if (switchEntity || switchScope) ...[
          LayoutBuilder(
            builder: (context, c) {
              if (!switchEntity) return scope;
              if (!switchScope) return entity;
              if (c.maxWidth < 610) {
                return Column(
                  children: [entity, const SizedBox(height: 8), scope],
                );
              }
              return Row(
                children: [
                  Expanded(child: entity),
                  const SizedBox(width: 16),
                  Expanded(child: scope),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
        ],
        IosSearchBar(
          controller: _search,
          hintText: _entity == SalesEntity.houses
              ? 'Адрес, кадастр, ФИАС или ГИС'
              : 'Адрес, кв. 8, ЛС или ГИС',
          onChanged: (value) => _load(debounce: value.trim().isNotEmpty),
          onSubmitted: () => _load(),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
          child: Text(
            switchScope
                ? 'Текущие данные организации. «Нет в ГИС ЖКХ» — только по отметке сверки при загрузке.'
                : 'Данные организации на текущий момент.',
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
        ),
        if (page != null) ...[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 6,
            children: [
              Text(
                'Найдено ${_count.format(page.total)}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (_canExport(rights) && page.total > 0)
                if (busy)
                  TextButton(
                    onPressed: () => setState(_cancel),
                    child: const Text('Отменить'),
                  )
                else
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final format in [QueryFile.xlsx, QueryFile.pdf])
                        FilledButton.tonalIcon(
                          onPressed: () => _download(format),
                          icon: Icon(
                            format == QueryFile.xlsx
                                ? Icons.table_chart_outlined
                                : Icons.picture_as_pdf_outlined,
                            size: 17,
                          ),
                          label: Text(
                            format == QueryFile.xlsx ? 'Excel' : 'PDF',
                          ),
                        ),
                    ],
                  ),
            ],
          ),
          if (busy) ...[
            Text('Готовим ${_exporting!.label}…'),
            const LinearProgressIndicator(),
          ] else if (_notice != null)
            Text(_notice!, style: TextStyle(color: colors.primary))
          else if (page.total > page.rows.length && _canExport(rights))
            Text(
              'В файл войдут все найденные записи.',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          if (page.total > _size) _pagination(page),
        ],
        const SizedBox(height: 10),
      ],
    );
  }

  Widget _footer() {
    final page = _page;
    if (page != null && page.rows.isNotEmpty) {
      return page.total > _size ? _pagination(page) : const SizedBox.shrink();
    }
    if (page == null && _error == null) return const LinearProgressIndicator();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(
        children: [
          Icon(
            _error == null
                ? Icons.search_off_rounded
                : Icons.cloud_off_outlined,
            size: 34,
          ),
          const SizedBox(height: 8),
          Text(
            _error ?? 'По этим условиям записей нет',
            textAlign: TextAlign.center,
          ),
          if (_error != null)
            TextButton(
              onPressed: () => _load(offset: _offset),
              child: const Text('Повторить'),
            )
          else if (_search.text.isNotEmpty || _scope != SalesScope.all)
            TextButton(
              onPressed: () {
                _search.clear();
                _scope = SalesScope.all;
                _load();
              },
              child: const Text('Сбросить фильтры'),
            ),
        ],
      ),
    );
  }

  Widget _pagination(SalesPage page) {
    final end = _offset + page.rows.length;
    return Row(
      children: [
        Expanded(
          child: Text(
            '${_count.format(_offset + 1)}–${_count.format(end)} из ${_count.format(page.total)}',
          ),
        ),
        IconButton(
          tooltip: 'Предыдущая страница',
          icon: const Icon(Icons.chevron_left_rounded),
          onPressed: _offset > 0 && _exporting == null
              ? () => _load(offset: (_offset - _size).clamp(0, _offset))
              : null,
        ),
        IconButton(
          tooltip: 'Следующая страница',
          icon: const Icon(Icons.chevron_right_rounded),
          onPressed: end < page.total && _exporting == null
              ? () => _load(offset: end)
              : null,
        ),
      ],
    );
  }
}

class _SalesTile extends StatelessWidget {
  const _SalesTile({super.key, required this.row, required this.premise});
  final SalesRow row;
  final bool premise;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final address = compactHouseAddress(row.address).label;
    final title = premise && row.number != null
        ? '$address · № ${row.number}'
        : address;
    final gis = row.details[premise ? 'ГИС № помещения' : 'ГИС № дома'];
    final kind = row.details[premise ? 'Тип помещения' : 'Тип дома'];
    final area = row.details['Площадь, м²'];
    final units = row.details['Помещений из источника'];
    final info = [
      ?kind,
      if (area != null) '$area м²',
      if (!premise && units != null) 'Помещений в реестре $units',
      if (gis != null) 'ГИС № $gis',
    ].join(' · ');
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final status = Container(
      decoration: BoxDecoration(
        color: colors.error.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(7),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Text(
        'Нет в ГИС ЖКХ',
        style: TextStyle(
          color: colors.error,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      elevation: 0,
      color: colors.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant, width: .5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        shape: const Border(),
        collapsedShape: const Border(),
        title: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (wide && row.missing) status,
          ],
        ),
        subtitle: info.isEmpty && (!row.missing || wide)
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (info.isNotEmpty)
                    Text(
                      info,
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                  if (!wide && row.missing)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: status,
                    ),
                ],
              ),
        children: [Builder(builder: (_) => _details(context))],
      ),
    );
  }

  Widget _details(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fields = {
      'Адрес дома': row.address,
      'ID дома': row.houseId.toString(),
      if (premise) 'ID помещения': row.id.toString(),
      if (row.notes.isNotEmpty) 'Примечание': row.notes,
      ...row.details,
    };
    return SelectionArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Divider(color: colors.outlineVariant, height: 16),
            for (final e in fields.entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 2,
                      child: Text(
                        e.key,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 3,
                      child: Text(
                        e.value,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
