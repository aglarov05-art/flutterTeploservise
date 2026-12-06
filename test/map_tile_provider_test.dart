import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';

void main() {
  test('all 5 map tile options resolve to distinct, key-free tile URLs in light & dark mode', () {
    expect(mapTileDisplayOptions.length, equals(5));
    expect(
      mapTileDisplayOptions.map((o) => o.source).toSet(),
      equals(MapTileSource.values.toSet()),
    );

    for (final isDark in [false, true]) {
      final resolvedUrls = <String>{};
      for (final option in mapTileDisplayOptions) {
        final cfg = resolveMapTileConfig(option.source, isDark: isDark);
        expect(cfg.urlTemplate, startsWith('https://'));
        // CARTO и Stadia требуют API-ключ и отдают заглушку / 401 — их быть не должно.
        expect(cfg.urlTemplate, isNot(contains('cartocdn.com')));
        expect(cfg.urlTemplate, isNot(contains('stadiamaps.com')));
        expect(cfg.maxNativeZoom, inInclusiveRange(16, 19));
        if (cfg.urlTemplate.contains('{s}')) {
          expect(cfg.subdomains, isNotEmpty);
        }
        resolvedUrls.add(cfg.urlTemplate);
      }
      // Все 5 кнопок должны соответствовать разным источникам, а не дублировать один URL.
      expect(resolvedUrls.length, equals(5));
    }

    // В тёмной теме Минимализм использует нативную тёмную карту Esri без инверсии.
    final minimalDark = resolveMapTileConfig(MapTileSource.cartoPositron, isDark: true);
    expect(minimalDark.urlTemplate, contains('World_Dark_Gray_Base'));
    expect(minimalDark.needsDarkFilter, isFalse);

    final minimalLight = resolveMapTileConfig(MapTileSource.cartoPositron, isDark: false);
    expect(minimalLight.urlTemplate, contains('World_Light_Gray_Base'));
    expect(minimalLight.needsDarkFilter, isFalse);
  });
}
