import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/widgets/house_detail/house_media_docs.dart';

import 'offline/fake_adapter.dart';

void main() {
  testWidgets('Похожие документы на 320 различимы до скачивания', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const address = 'Улица Академика Королёва, дом 116, корпус 4, строение 25А';
    const title =
        'Акт обследования отопления многоквартирного дома за декабрь 2026 года';
    const name =
        'Акт_обследования_отопления_многоквартирного_дома_2026_12_подъезд';
    const notes =
        'Обследование стояков отопления перед сдачей работ. Приложение к акту от 12 декабря 2026 г.';
    final docs = [
      for (var i = 1; i <= 2; i++)
        {
          'id': i,
          'title': '$title — подъезд $i',
          'filename': '${name}_0$i.${i == 1 ? 'pdf' : 'xlsx'}',
          'description': '$notes Подъезд $i, этаж ${i + 5}.',
          'download_url': '/api/v1/demo/$i',
        },
    ];
    final api = FakeAdapter();
    api.on(
      'GET',
      '/api/v1/house-documents/by-location/42',
      (_) => FakeReply(200, docs),
    );
    final dio = fakeDio(api);
    addTearDown(dio.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showHouseDocumentsSheet(
                  context,
                  locationId: 42,
                  houseName: address,
                ),
                child: const Text('Документы дома'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Документы дома'));
    await tester.pumpAndSettle();
    expect(
      tester
          .renderObject<RenderParagraph>(find.text(address))
          .didExceedMaxLines,
      isFalse,
    );
    for (final doc in docs) {
      expect(find.byTooltip('Скачать ${doc['filename']}'), findsOneWidget);
      expect(find.byTooltip('Удалить ${doc['filename']}'), findsOneWidget);
      for (final key in ['title', 'filename', 'description']) {
        final text = find.text(doc[key] as String);
        expect(
          tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
          isFalse,
        );
      }
    }
    final lastTitle = find.text(docs.last['title'] as String);
    await tester.ensureVisible(lastTitle);
    await tester.pumpAndSettle();
    await tester.tap(lastTitle);
    await tester.pumpAndSettle();
    expect(find.text('Файл: ${name}_02.xlsx'), findsOneWidget);
    expect(find.text('$notes Подъезд 2, этаж 7.'), findsNWidgets(2));
    expect(api.requests, hasLength(1));
    // Не вызываем системный диалог сохранения, проверяем выбранный URL.
    api.on('GET', '/api/v1/demo/2', (_) => const FakeReply(404));
    await tester.tap(find.text('Скачать'));
    await tester.pumpAndSettle();
    expect(api.calls, [
      'GET /api/v1/house-documents/by-location/42',
      'GET /api/v1/demo/2',
    ]);
  });
}
