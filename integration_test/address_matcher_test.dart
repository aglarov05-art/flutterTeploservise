import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/address_compare_screen.dart';
import 'package:teploservice_flutter/services/address_matcher_service.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:xml/xml.dart';

class _LocalSettings extends SecureStorageService {
  @override
  Future<AddressMatcherApiCredentials> getAddressMatcherCredentials() async =>
      const AddressMatcherApiCredentials();

  @override
  Future<bool> getAiDataConsent(String provider) async => false;
}

Future<void> _verifyWorkbook(File file, int total) async {
  final book = ZipDecoder().decodeBytes(await file.readAsBytes(), verify: true);
  final sheet = book.findFile('xl/worksheets/sheet1.xml')!;
  final rows = XmlDocument.parse(
    utf8.decode(sheet.content),
  ).findAllElements('row');
  expect(rows, hasLength(total + 1));
  final strings = book.findFile('xl/sharedStrings.xml');
  final dictionary = strings == null
      ? <String>[]
      : XmlDocument.parse(
          utf8.decode(strings.content),
        ).findAllElements('si').map((e) => e.innerText).toList();
  final headers = rows.first
      .findElements('c')
      .map(
        (cell) => cell.getAttribute('t') == 's'
            ? dictionary[int.parse(cell.innerText)]
            : cell.innerText,
      );
  expect(
    headers,
    containsAll([
      'Статус Pulse AI',
      'Комментарий Pulse AI',
      'Комментарий по помещению',
    ]),
  );
}

// Инструкция к локальному прогону находится в integration_test/README.md.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const api = String.fromEnvironment('MATCHER_API');
  const folder = String.fromEnvironment('MATCHER_DIR');
  for (final reverse in [false, true]) {
    final direction = reverse ? 'reverse' : 'forward';
    testWidgets(
      'Два файла → сверка домов → Excel ($direction)',
      (t) async {
        final uri = Uri.parse(api);
        expect(
          uri.host,
          '127.0.0.1',
          reason: 'Используйте локальный тестовый сервер',
        );
        expect(uri.scheme, anyOf('http', 'https'));
        final token = File('$folder/token.txt');
        final output = File('$folder/$direction.xlsx');
        expect(output.existsSync(), isFalse, reason: 'Выберите чистый каталог');
        final dio = Dio(
          BaseOptions(
            baseUrl: api,
            followRedirects: false,
            headers: {
              if (token.existsSync())
                'Authorization':
                    'Bearer ${(await token.readAsString()).trim()}',
            },
          ),
        );
        addTearDown(() => dio.close(force: true));
        final paths = <String>[];
        int? total;
        dio.interceptors.add(
          InterceptorsWrapper(
            onResponse: (response, handler) {
              final path = response.requestOptions.path;
              paths.add(path);
              if (path.endsWith('/status') &&
                  path.contains('/sessions/') &&
                  response.data['status'] == 'completed') {
                total = response.data['stats']['total'] as int;
              }
              handler.next(response);
            },
          ),
        );
        var picked = 0;
        var saved = false;
        await binding.setSurfaceSize(const Size(1440, 1160));
        addTearDown(() => binding.setSurfaceSize(null));
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              addressMatcherServiceProvider.overrideWithValue(
                AddressMatcherService(dio),
              ),
              secureStorageServiceProvider.overrideWithValue(_LocalSettings()),
              isOfflineProvider.overrideWithValue(false),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              home: AddressCompareScreen(
                filePickerOverride: () async {
                  final name = (reverse
                      ? ['B.xlsx', 'A.xlsx']
                      : ['A.xlsx', 'B.xlsx'])[picked++];
                  final file = File('$folder/$name');
                  return PlatformFile(
                    name: name,
                    size: await file.length(),
                    path: file.path,
                  );
                },
                fileSaveOverride: (src, _) async {
                  await output.create(exclusive: true);
                  await src.copy(output.path);
                  saved = true;
                  return output.path;
                },
              ),
            ),
          ),
        );
        Future<void> wait(bool Function() check, String step) async {
          // При первом обращении сервер может загружать и индексировать регион ГАР.
          for (var i = 0; i < 1600; i++) {
            await t.pump(const Duration(milliseconds: 100));
            if (check()) return;
          }
          fail('Нет результата — $step. HTTP $paths');
        }

        Future<void> click(Finder node) async {
          await wait(() => node.evaluate().isNotEmpty, '$node');
          await t.ensureVisible(node);
          await t.pump(const Duration(milliseconds: 230));
          await t.tap(node);
          await t.pump(const Duration(milliseconds: 130));
        }

        await wait(
          () => paths.any((p) => p.endsWith('/server-db/preview')),
          'загрузка',
        );
        await click(find.text('Два файла Excel/CSV'));
        for (var i = 1; i <= 2; i++) {
          await click(find.text('Выбрать .xlsx / .csv').first);
          await wait(
            () => find.text('Заменить файл').evaluate().length == i,
            'загрузка $i',
          );
        }
        await click(find.byKey(const ValueKey('start_comparison_btn')));
        await click(find.byKey(const ValueKey('pulse_report')));
        await wait(
          () => find
              .byKey(const ValueKey('export_live_preview_table'))
              .evaluate()
              .isNotEmpty,
          'предпросмотр',
        );
        await click(find.byKey(const ValueKey('download_excel_btn')));
        final confirm = find.text('Скачать как есть');
        await wait(
          () => confirm.evaluate().isNotEmpty || saved,
          'подтверждение',
        );
        if (!saved) await click(confirm);
        await wait(() => saved, 'сохранение');
        expect(paths.where((p) => p.endsWith('/files/upload')), hasLength(2));
        expect(paths.where((p) => p.endsWith('/export.xlsx')), hasLength(1));
        expect(paths.where((p) => p.endsWith('/enrich')), isEmpty);
        expect(total, greaterThan(0));
        await _verifyWorkbook(output, total!);
        await t.pumpWidget(const SizedBox.shrink());
      },
      skip: api.isEmpty || folder.isEmpty,
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
