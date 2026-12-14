// Chrome с реальными шрифтами приложения запускается через tool/test_incident_print_web.sh.
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb, SynchronousFuture;
import 'package:flutter_test/flutter_test.dart';

// В Chrome flutter test отдаёт файлы из test/.
// До запуска виртуальных часов загружаем оба настоящих TTF с локального сервера.
void registerIncidentPrintFonts() {
  if (!kIsWeb) return;
  final fonts = <String, ByteData>{};
  setUpAll(() async {
    const path = String.fromEnvironment('INCIDENT_TEST_FONTS');
    if (path.isEmpty) {
      throw StateError(
        'Для запуска в Chrome используйте tool/test_incident_print_web.sh',
      );
    }
    final client = Dio();
    try {
      for (final name in ['Roboto-Regular.ttf', 'Roboto-Bold.ttf']) {
        final response = await client.getUri<List<int>>(
          Uri.base.replace(path: '$path/$name'),
          options: Options(responseType: ResponseType.bytes),
        );
        fonts['assets/fonts/$name'] = Uint8List.fromList(
          response.data!,
        ).buffer.asByteData();
      }
    } finally {
      client.close();
    }
  });
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) {
          final key = utf8.decode(Uint8List.sublistView(message!));
          return SynchronousFuture(fonts[key]);
        });
  });
}
