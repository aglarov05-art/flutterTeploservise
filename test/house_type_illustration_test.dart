import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/widgets/house_type_illustration.dart';

class _MissingImages extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage(<String, Object>{})!;
    }
    throw FlutterError('Missing asset: $key');
  }
}

Widget _host(Widget child, {double ratio = 2, bool dark = false}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(devicePixelRatio: ratio),
        child: Theme(
          data: dark ? ThemeData.dark() : ThemeData.light(),
          child: Center(child: child),
        ),
      ),
    );

void main() {
  const files = {
    HouseBuildingKind.mkd: 'mkd',
    HouseBuildingKind.privateHouse: 'private_house',
    HouseBuildingKind.block: 'block',
    HouseBuildingKind.unknown: 'unknown',
  };
  for (final entry in files.entries) {
    testWidgets('decodes the bundled ${entry.value} thumbnail', (tester) async {
      const size = 42.0;
      final path = 'assets/images/house_types/${entry.value}.png';
      final ratio = entry.key == HouseBuildingKind.unknown ? 5.0 : 2.0;
      final pixels = ratio == 5 ? 192 : 84;
      await tester.pumpWidget(_host(const SizedBox(), ratio: ratio));
      final context = tester.element(find.byType(SizedBox));
      Object? decodeError;
      await tester.runAsync(
        () => precacheImage(
          ResizeImage(AssetImage(path), width: pixels),
          context,
          onError: (error, stack) => decodeError = error,
        ),
      );
      expect(decodeError, isNull, reason: 'Cannot decode $path');
      for (final dark in [false, true]) {
        await tester.pumpWidget(
          _host(
            HouseTypeIllustration(kind: entry.key, size: size),
            ratio: ratio,
            dark: dark,
          ),
        );
        final image = tester.widget<Image>(find.byType(Image));
        final provider = image.image as ResizeImage;
        expect((provider.imageProvider as AssetImage).assetName, path);
        expect(provider.width, pixels);
        expect(image.filterQuality, FilterQuality.medium);
        final decoded = tester.widget<RawImage>(find.byType(RawImage)).image!;
        expect(decoded.width, pixels);
        expect(decoded.height, pixels);
        expect(tester.getSize(find.byType(Image)), const Size.square(size));
      }
    });
  }

  testWidgets(
    'rounded inner border and dark theme overlay survive a missing asset',
    (tester) async {
      final missing = _MissingImages();
      for (final dark in [false, true]) {
        await tester.pumpWidget(
          _host(
            DefaultAssetBundle(
              bundle: missing,
              child: const HouseTypeIllustration(kind: HouseBuildingKind.mkd),
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final clip = tester.widget<ClipRRect>(find.byType(ClipRRect));
        expect(clip.borderRadius, BorderRadius.circular(48 * .27));
        final box = tester.widget<DecoratedBox>(find.byType(DecoratedBox));
        expect(box.position, DecorationPosition.foreground);
        final decoration = box.decoration as BoxDecoration;
        expect(decoration.borderRadius, clip.borderRadius);
        final side = (decoration.border! as Border).top;
        expect(side.width, .5);
        expect(side.strokeAlign, BorderSide.strokeAlignInside);
        expect(side.color.a, inExclusiveRange(0, .5));
        if (dark) {
          expect(decoration.color!.a, inExclusiveRange(0, .5));
          expect(decoration.color!.computeLuminance(), lessThan(.1));
        } else {
          expect(decoration.color, isNull);
        }
        final fallback = find.descendant(
          of: find.byType(Image),
          matching: find.byType(CustomPaint),
        );
        expect(tester.widget<CustomPaint>(fallback).painter, isNotNull);
        expect(tester.getSize(fallback), const Size.square(48));
      }
    },
  );
}
