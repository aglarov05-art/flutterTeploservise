import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../models/location_models.dart';
import '../services/tenant_service.dart';
import '../utils/compact_house_address.dart';
import '../utils/directory_search.dart';
import '../utils/house_row_search.dart';
import 'house_kind_filter.dart';
import 'ios_ui.dart';

const documentHousePath = '/payment-documents/locations';
const reportHousePath = '/payment-documents/reports/filters';

/// Both document catalogues expose an optional paged subset. An older
/// server can still send the entire catalogue in response to the first GET.
class DocumentHouseOptions extends ChangeNotifier {
  static const pageSize = 150;
  final Dio dio;
  final bool report;
  final List<DirectoryRow> initial;
  // The paged payment-document API describes only houses with documents.
  // Neither its first page nor the general directory determines its kinds.
  late final _local = initial.length == pageSize
      ? null
      : HouseRowSearch(initial);
  HouseBuildingKind? _kind;
  HouseBuildingKind? get selectedKind => _kind;
  bool _disposed = false;
  Set<HouseBuildingKind> _pagedKinds = const {};
  String get _path => report ? reportHousePath : documentHousePath;
  final Map<int, String>? boilers;
  final _session = TenantService.sessionGeneration;
  final _ids = <Object>{};
  Timer? _timer;
  int _request = 0;
  String query = '';
  List<DirectoryRow> rows;
  bool loading = false;
  bool failed = false;
  bool more;

  DocumentHouseOptions(
    this.dio,
    this.initial, {
    this.report = false,
    this.boilers,
  }) : rows = initial,
       more = initial.length == pageSize {
    _ids.addAll(initial.map((h) => h['id'] as Object));
    if (more && initial.first.containsKey('gis_house_kind')) {
      unawaited(_readKinds());
    }
  }

  Future<void> _readKinds() async {
    try {
      final result = await dio.get(
        _path,
        queryParameters: const {'house_kinds_only': true, 'limit': 1},
      );
      if (_disposed || _session != TenantService.sessionGeneration) return;
      final data = result.data;
      if (data is! Map || data['house_kinds'] is! List) return;
      _pagedKinds = (data['house_kinds'] as List)
          .map(HouseBuildingKind.fromGis)
          .toSet();
      notifyListeners();
    } on DioException {
      // The address search remains usable without the optional summary.
    }
  }

  Widget kindFilter({EdgeInsetsGeometry padding = EdgeInsets.zero}) =>
      HouseKindFilter(
        value: _kind,
        kinds: _local?.kinds ?? _pagedKinds,
        padding: padding,
        onChanged: (value) => _filter(query, value),
      );

  static Future<List<DirectoryRow>> firstPage(
    Dio dio, {
    String query = '',
  }) async {
    final session = TenantService.sessionGeneration;
    final response = await dio.get(
      documentHousePath,
      queryParameters: {
        if (query.trim().isNotEmpty) 'q': query.trim(),
        'limit': pageSize,
        'skip': 0,
      },
    );
    if (session != TenantService.sessionGeneration) {
      throw StateError('Stale house page');
    }
    return (response.data as List).cast<DirectoryRow>();
  }

  void search(String value) => _filter(value.trim(), _kind);

  void _filter(String next, HouseBuildingKind? kind) {
    if (next == query && kind == _kind) return;
    final typeChanged = kind != _kind;
    query = next;
    _kind = kind;
    _timer?.cancel();
    ++_request;
    failed = false;
    if (_local != null || (next.isEmpty && kind == null)) {
      rows = _local?.search(next, _kind, boilers: boilers) ?? initial;
      more = next.isEmpty && initial.length == pageSize;
      loading = false;
      _ids
        ..clear()
        ..addAll(rows.map((h) => h['id'] as Object));
    } else {
      rows = [];
      _ids.clear();
      loading = true;
      more = false;
      _timer = Timer(
        typeChanged ? Duration.zero : const Duration(milliseconds: 300),
        _load,
      );
    }
    notifyListeners();
  }

  Future<void> _load() async {
    final request = ++_request;
    loading = true;
    failed = false;
    notifyListeners();
    try {
      if (_session != TenantService.sessionGeneration) {
        throw StateError('Stale house lookup');
      }
      final response = await dio.get(
        _path,
        queryParameters: {
          if (query.isNotEmpty) 'q': query,
          'gis_house_kind': ?_kind?.filterCode,
          'skip': rows.length,
          'limit': pageSize,
        },
      );
      if (request != _request || _session != TenantService.sessionGeneration) {
        return;
      }
      final data = report ? response.data['locations'] : response.data;
      final raw = (data as List).cast<DirectoryRow>();
      if (_kind != null &&
          raw.any(
            (row) => HouseBuildingKind.fromGis(row['gis_house_kind']) != _kind,
          )) {
        throw const FormatException(
          'Unexpected house type in document directory',
        );
      }
      // Pre-pagination servers ignore q/limit/skip. When exactly one page
      // existed, the first response alone could not distinguish the two.
      final ignoresQuery =
          raw.length > pageSize ||
          (query.isNotEmpty &&
              rows.isEmpty &&
              raw.length == initial.length &&
              raw.asMap().entries.every(
                (e) => e.value['id'] == initial[e.key]['id'],
              ));
      final page = ignoresQuery
          ? AddressSearchQuery(query).houseRows(raw, boilers: boilers)
          : raw;
      final fresh = page.where((h) => _ids.add(h['id'] as Object)).toList();
      rows = [...rows, ...fresh];
      more = fresh.isNotEmpty && page.length == pageSize;
    } catch (_) {
      if (request == _request) failed = true;
    } finally {
      if (request == _request) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Widget get footer {
    if (loading) return const Center(child: LinearProgressIndicator());
    if (failed || more) {
      return TextButton(
        onPressed: _load,
        child: Text(failed ? 'Повторить загрузку домов' : 'Показать ещё дома'),
      );
    }
    if (rows.isEmpty) return const Center(child: Text('Дома не найдены'));
    return const SizedBox.shrink();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_request;
    _timer?.cancel();
    super.dispose();
  }
}

Future<DirectoryRow?> pickDocumentHouse(
  BuildContext context,
  Dio dio,
  List<DirectoryRow> initial, {
  int? selectedId,
  bool allowAll = false,
  String title = 'Выбор дома',
}) => showModalBottomSheet<DirectoryRow>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _DocumentHouseSheet(
    dio: dio,
    initial: initial,
    selectedId: selectedId,
    allowAll: allowAll,
    title: title,
  ),
);

class _DocumentHouseSheet extends StatefulWidget {
  final Dio dio;
  final List<DirectoryRow> initial;
  final int? selectedId;
  final bool allowAll;
  final String title;
  const _DocumentHouseSheet({
    required this.dio,
    required this.initial,
    required this.selectedId,
    required this.allowAll,
    required this.title,
  });

  @override
  State<_DocumentHouseSheet> createState() => _DocumentHouseSheetState();
}

class _DocumentHouseSheetState extends State<_DocumentHouseSheet> {
  final _search = TextEditingController();
  late final _options = DocumentHouseOptions(widget.dio, widget.initial)
    ..addListener(_refresh);

  void _refresh() => setState(() {});

  @override
  void dispose() {
    _options.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    heightFactor: MediaQuery.viewInsetsOf(context).bottom > 0 ? 1 : .78,
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        children: [
          if (MediaQuery.viewInsetsOf(context).bottom == 0)
            IosSheetHeader(
              title: widget.title,
              icon: Icons.apartment_rounded,
              iconColor: Theme.of(context).colorScheme.primary,
            ),
          IosSearchBar(
            controller: _search,
            hintText: 'Поиск дома...',
            onChanged: _options.search,
            onClear: () => _options.search(''),
          ),
          _options.kindFilter(padding: const EdgeInsets.only(top: 8)),
          if (widget.allowAll &&
              _options.query.isEmpty &&
              _options.selectedKind == null)
            ListTile(
              title: const Text('Все дома'),
              selected: widget.selectedId == null,
              onTap: () => Navigator.pop(context, <String, dynamic>{}),
            ),
          Expanded(
            child: ListView.builder(
              key: ValueKey((_options.query, _options._kind)),
              itemCount: _options.rows.length + 1,
              itemBuilder: (_, i) {
                if (i == _options.rows.length) return _options.footer;
                final row = _options.rows[i];
                final names = {row['name'], row['address']}
                    .whereType<String>()
                    .where((text) => text.trim().isNotEmpty)
                    .toList();
                if (names.isEmpty) names.add('Дом №${row['id']}');
                final label = names
                    .map((name) => compactHouseAddress(name, query: _options.query).label)
                    .toSet()
                    .join(' · ');
                final details = [
                  if (row['gis_unique_number'] != null ||
                      row.containsKey('gis_house_kind'))
                    houseRegistryText(
                      row['gis_house_kind'],
                      row['gis_unique_number'],
                    ),
                  if (row['docs_count'] != null)
                    '${row['docs_count']} документов',
                ];
                return ListTile(
                  title: Text(label, semanticsLabel: names.join(' · ')),
                  subtitle: details.isEmpty ? null : Text(details.join(' · ')),
                  trailing: widget.selectedId == row['id']
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(context, row),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
