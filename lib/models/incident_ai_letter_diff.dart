import 'dart:math' show max;
import 'dart:typed_data';

enum LetterChange { same, removed, added }

typedef LetterFragment = ({LetterChange change, String text});

final _words = RegExp(r'\s+|\S+');
final _lines = RegExp(r'[^\n]*\n|[^\n]+$');
const _maxCells = 1 << 18;

/// Сохраняет пробелы и переводы строк. Удалив фрагменты added или removed,
/// можно в точности восстановить исходное или изменённое письмо.
List<LetterFragment> compareLetters(String previous, String current) {
  final fragments = <LetterFragment>[];
  final buffer = StringBuffer();
  var kind = LetterChange.same;

  void flush() {
    if (buffer.isEmpty) return;
    fragments.add((change: kind, text: buffer.toString()));
    buffer.clear();
  }

  void append(LetterChange change, String text) {
    if (change != kind) flush();
    kind = change;
    buffer.write(text);
  }

  void compare(String before, String after, RegExp pattern) {
    List<String> split(String text) =>
        pattern.allMatches(text).map((m) => m[0]!).toList(growable: false);
    final a = split(before);
    final b = split(after);
    var start = 0;
    var endA = a.length;
    var endB = b.length;
    while (start < endA && start < endB && a[start] == b[start]) {
      start++;
    }
    while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
      endA--;
      endB--;
    }
    append(LetterChange.same, a.take(start).join());

    // LCS применяется только к изменившейся части. Для большого переписывания
    // переходим к строкам, затем к замене блока, ограничив матрицу 512 КиБ.
    final width = endB - start + 1;
    final cells = (endA - start + 1) * width;
    if (start == endA || start == endB || cells > _maxCells) {
      final left = a.getRange(start, endA).join();
      final right = b.getRange(start, endB).join();
      if (cells > _maxCells && pattern == _words) {
        compare(left, right, _lines);
      } else {
        append(LetterChange.removed, left);
        append(LetterChange.added, right);
      }
    } else {
      final lcs = Uint16List(cells);
      for (var i = endA - 1; i >= start; i--) {
        for (var j = endB - 1; j >= start; j--) {
          final p = (i - start) * width + j - start;
          lcs[p] = a[i] == b[j]
              ? 1 + lcs[p + width + 1]
              : max(lcs[p + width], lcs[p + 1]);
        }
      }
      var i = start;
      var j = start;
      while (i < endA || j < endB) {
        final p = (i - start) * width + j - start;
        if (i < endA && j < endB && a[i] == b[j]) {
          append(LetterChange.same, a[i++]);
          j++;
        } else if (j == endB || (i < endA && lcs[p + width] >= lcs[p + 1])) {
          append(LetterChange.removed, a[i++]);
        } else {
          append(LetterChange.added, b[j++]);
        }
      }
    }
    append(LetterChange.same, a.skip(endA).join());
  }

  compare(previous, current, _words);
  flush();
  return fragments;
}
