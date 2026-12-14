import 'dart:math' show min;

import 'package:pdf/widgets.dart' as pw;

/// pw.Table пересчитывает ширину всех ячеек на каждом переносе страницы.
/// Разделение на блоки ограничивает эту работу даже для очень длинных таблиц.
Iterable<pw.Widget> reportPdfTables(
  List<List<String>> rows,
  pw.Widget Function(List<List<String>> rows, bool last) buildTable,
) sync* {
  const blockSize = 250;
  for (var start = 0; start < rows.length; start += blockSize) {
    final end = min(rows.length, start + blockSize);
    if (start != 0) yield pw.NewPage();
    yield buildTable(rows.sublist(start, end), end == rows.length);
  }
}
