import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/utils/platform_info_io.dart';

void main() {
  group('normalizeWindowsPath', () {
    test('конвертирует слэши, схлопывает дубли и сохраняет пробелы/кириллицу', () {
      expect(
        normalizeWindowsPath(r'C:/Users/Иван Иванов/Downloads//Лицевые счета 2026.xlsx'),
        r'C:\Users\Иван Иванов\Downloads\Лицевые счета 2026.xlsx',
      );
    });

    test('убирает хвостовой слэш у папки, но сохраняет корень диска и UNC', () {
      expect(
        normalizeWindowsPath(r'C:\Users\User\Downloads\'),
        r'C:\Users\User\Downloads',
      );
      expect(normalizeWindowsPath(r'C:\'), r'C:\');
      expect(
        normalizeWindowsPath(r'\\server\share\Отчёты\'),
        r'\\server\share\Отчёты',
      );
    });

    test('пустая строка остаётся пустой', () {
      expect(normalizeWindowsPath('   '), '');
    });
  });

  group('windowsRevealExplorerArgs', () {
    test('передаёт /select, отдельным аргументом для путей с пробелами', () {
      const path = r'C:\Users\User Name\Downloads\Отчёт за декабрь 2026.pdf';
      final args = windowsRevealExplorerArgs(path, fileExists: true);
      expect(args, ['/select,', path]);
    });

    test('при запятой в имени файла открывает родительскую папку', () {
      const path = r'C:\Users\User\Downloads\Иванов, И.И..pdf';
      final args = windowsRevealExplorerArgs(path, fileExists: true);
      expect(args, [r'C:\Users\User\Downloads']);
    });

    test('если файл отсутствует, открывает родительскую папку', () {
      const path = r'C:\Users\User\Downloads\missing.xlsx';
      final args = windowsRevealExplorerArgs(path, fileExists: false);
      expect(args, [r'C:\Users\User\Downloads']);
    });
  });
}
