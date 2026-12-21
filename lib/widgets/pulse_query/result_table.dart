import 'package:flutter/material.dart';

import '../../models/pulse_query_result.dart';

class QueryTable extends StatefulWidget {
  const QueryTable(
    this.result, {
    super.key,
    required this.asList,
    this.onDrill,
  });

  final PulseQueryResult result;
  final bool asList;
  final ValueChanged<int>? onDrill;

  @override
  State<QueryTable> createState() => _QueryTableState();
}

class _QueryTableState extends State<QueryTable> {
  static const _pageSize = 100;
  final _top = GlobalKey();
  int? _column;
  int _offset = 0;
  bool _asc = true;
  late final _order = List.generate(widget.result.rows.length, (i) => i);

  void _sort(int column, bool asc) {
    final rows = widget.result.rows;
    setState(() {
      _column = column;
      _asc = asc;
      _offset = 0;
      _order.sort((a, b) {
        final x = rows[a][column];
        final y = rows[b][column];
        if (x == y) return a.compareTo(b);
        if (x == null || y == null) return x == null ? 1 : -1;
        final comparison = x is num && y is num
            ? x.compareTo(y)
            : x.toString().toLowerCase().compareTo(y.toString().toLowerCase());
        return asc ? comparison : -comparison;
      });
    });
  }

  void _page(int step) {
    setState(() => _offset += step * _pageSize);
    Scrollable.ensureVisible(_top.currentContext!);
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.result;
    final page = _order.skip(_offset).take(_pageSize);
    final theme = Theme.of(context);
    return Column(
      key: _top,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.asList)
          for (final i in page)
            Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (j, column) in data.columns.indexed)
                      Text(
                        '${column.label} · ${data.displayRows[i][j]}',
                        style: j == 0
                            ? theme.textTheme.titleSmall
                            : theme.textTheme.bodyMedium,
                      ),
                    if (widget.onDrill != null)
                      TextButton.icon(
                        onPressed: () => widget.onDrill!(i),
                        icon: const Icon(Icons.manage_search),
                        label: const Text('Показать записи'),
                      ),
                  ],
                ),
              ),
            )
        else
          LayoutBuilder(
            builder: (context, size) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: size.maxWidth),
                child: DataTable(
                  sortColumnIndex: _column,
                  sortAscending: _asc,
                  horizontalMargin: 8,
                  columnSpacing: 14,
                  dataRowMinHeight: 40,
                  dataRowMaxHeight: double.infinity,
                  headingRowHeight: 56,
                  headingTextStyle: theme.textTheme.labelLarge,
                  columns: [
                    for (final column in data.columns)
                      DataColumn(
                        label: Flexible(
                          child: Tooltip(
                            message: column.label,
                            child: Text(
                              column.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        numeric: column.measure,
                        onSort: _sort,
                      ),
                    if (widget.onDrill != null)
                      const DataColumn(label: Text('Записи')),
                  ],
                  rows: [
                    for (final i in page)
                      DataRow(
                        cells: [
                          for (final (j, value) in data.displayRows[i].indexed)
                            DataCell(
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 250,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  child: Text(
                                    value,
                                    style: data.columns[j].measure
                                        ? theme.textTheme.titleSmall
                                        : theme.textTheme.bodyMedium,
                                  ),
                                ),
                              ),
                            ),
                          if (widget.onDrill != null)
                            DataCell(
                              IconButton(
                                tooltip: 'Показать записи',
                                onPressed: () => widget.onDrill!(i),
                                icon: const Icon(Icons.manage_search),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        if (_order.length > _pageSize)
          Row(
            children: [
              Expanded(
                child: Text(
                  '${_offset + 1}–${_offset + page.length} из ${_order.length}',
                ),
              ),
              IconButton(
                tooltip: 'Предыдущая страница',
                icon: const Icon(Icons.chevron_left),
                onPressed: _offset == 0 ? null : () => _page(-1),
              ),
              IconButton(
                tooltip: 'Следующая страница',
                icon: const Icon(Icons.chevron_right),
                onPressed: _offset + page.length < _order.length
                    ? () => _page(1)
                    : null,
              ),
            ],
          ),
      ],
    );
  }
}
