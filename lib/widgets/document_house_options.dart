import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../services/tenant_service.dart';
import '../utils/directory_search.dart';
import 'ios_ui.dart';
import '../models/location_models.dart';

const documentHousePath = '/payment-documents/locations';
const reportHousePath = '/payment-documents/reports/filters';

/// Both document catalogues expose an optional paged subset. An older
/// server can still send the entire catalogue in response to the first GET.
class DocumentHouseOptions extends ChangeNotifier {
  static const pageSize = 150;
  final Dio dio;
  final bool report;
  final List<DirectoryRow> initial;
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
  }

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

  void search(String value) {
    final next = value.trim();
    if (next == query) return;
    query = next;
    _timer?.cancel();
    ++_request;
    failed = false;
    if (next.isEmpty || initial.length != pageSize) {
      rows = next.isEmpty
          ? initial
          : AddressSearchQuery(next).houseRows(initial, boilers: boilers);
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
      _timer = Timer(const Duration(milliseconds: 300), _load);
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
        report ? reportHousePath : documentHousePath,
        queryParameters: {
          if (query.isNotEmpty) 'q': query,
          'skip': rows.length,
          'limit': pageSize,
        },
      );
      if (request != _request || _session != TenantService.sessionGeneration) {
        return;
      }
      final data = report ? response.data['locations'] : response.data;
      final raw = (data as List).cast<DirectoryRow>();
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
  late final _options = DocumentHouseOptions(widget.dio, widget.initial);

  @override
  void dispose() {
    _options.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    heightFactor: .78,
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        children: [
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
          if (widget.allowAll)
            ListTile(
              title: const Text('Все дома'),
              selected: widget.selectedId == null,
              onTap: () => Navigator.pop(context, <String, dynamic>{}),
            ),
          Expanded(
            child: ListenableBuilder(
              listenable: _options,
              builder: (_, _) => ListView.builder(
                key: ValueKey(_options.query),
                itemCount: _options.rows.length + 1,
                itemBuilder: (_, i) {
                  if (i == _options.rows.length) return _options.footer;
                  final row = _options.rows[i];
                  final label = {row['name'], row['address']}
                      .whereType<String>()
                      .where((text) => text.trim().isNotEmpty)
                      .join(' · ');
                  final details = [
                    if (row['gis_unique_number'] != null || row.containsKey('gis_house_kind'))
                      houseRegistryText(row['gis_house_kind'], row['gis_unique_number']),
                    if (row['docs_count'] != null) '${row['docs_count']} документов',
                  ];
                  return ListTile(
                    title: Text(label.isEmpty ? 'Дом №${row['id']}' : label),
                    subtitle: details.isEmpty ? null : Text(details.join(' · ')),
                    trailing: widget.selectedId == row['id']
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.pop(context, row),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
