import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/location_models.dart';

/// Decorative thumbnail. The address row supplies the accessible type label.
class HouseTypeIllustration extends StatelessWidget {
  const HouseTypeIllustration({super.key, required this.kind, this.size = 48})
    : assert(size >= 0);

  final HouseBuildingKind kind;
  final double size;

  String get _fileName => switch (kind) {
    HouseBuildingKind.mkd => 'mkd',
    HouseBuildingKind.privateHouse => 'private_house',
    HouseBuildingKind.block => 'block',
    HouseBuildingKind.unknown => 'unknown',
  };

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(size * .27);
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(
      1,
      192,
    );
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: radius,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            color: dark ? const Color(0x29121C2B) : null,
            borderRadius: radius,
            border: Border.all(
              color: dark ? const Color(0x33FFFFFF) : const Color(0x20182C43),
              width: .5,
            ),
          ),
          child: Image.asset(
            'assets/images/house_types/$_fileName.png',
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
            cacheWidth: pixels,
            excludeFromSemantics: true,
            errorBuilder: (context, error, stackTrace) =>
                CustomPaint(painter: _HousePainter(kind, dark)),
          ),
        ),
      ),
    );
  }
}

class _HousePainter extends CustomPainter {
  const _HousePainter(this.kind, this.dark);

  final HouseBuildingKind kind;
  final bool dark;

  // Share the four vector drawings per theme across all rows and pixel ratios.
  static final _pictures = <(HouseBuildingKind, bool), ui.Picture>{};

  @override
  void paint(Canvas canvas, Size size) {
    final picture = _pictures.putIfAbsent((kind, dark), () {
      final recorder = ui.PictureRecorder();
      _HouseDrawing(Canvas(recorder), dark).draw(kind);
      return recorder.endRecording();
    });
    final side = size.shortestSide;
    canvas.save();
    canvas.translate((size.width - side) / 2, (size.height - side) / 2);
    canvas.scale(side / 48);
    canvas.drawPicture(picture);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HousePainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.dark != dark;
}

/// All dimensions are in a 48 × 48 viewport. Shared baseline at y = 39.
class _HouseDrawing {
  _HouseDrawing(this.canvas, this.dark);

  final Canvas canvas;
  final bool dark;
  final _paint = Paint();

  void _box(double x, double y, double w, double h, int color, [double r = 0]) {
    final rect = Rect.fromLTWH(x, y, w, h);
    _paint.color = Color(color);
    if (r == 0) {
      canvas.drawRect(rect, _paint);
    } else {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(r)),
        _paint,
      );
    }
  }

  void _disc(double x, double y, double r, int color) =>
      canvas.drawCircle(Offset(x, y), r, _paint..color = Color(color));

  void _base(int light, int shade, int ground) {
    _box(0, 0, 48, 48, dark ? shade : light, 13);
    _box(5, 38, 38, 2, ground, 1);
  }

  void draw(HouseBuildingKind kind) {
    switch (kind) {
      case HouseBuildingKind.mkd:
        _apartments();
      case HouseBuildingKind.privateHouse:
        _cottage();
      case HouseBuildingKind.block:
        _terrace();
      case HouseBuildingKind.unknown:
        _neutral();
    }
  }

  void _apartments() {
    _base(0xFFE5F2FF, 0xFF1A334E, 0xFF82AFDF);
    _box(14, 6, 8, 5, 0xFF649DE6, 1);
    _box(10, 10, 28, 29, 0xFF5799E7);
    _box(10, 10, 19, 29, dark ? 0xFF9CCBFD : 0xFFB4DBFF);
    _box(9, 9, 30, 3, 0xFF2C6CC3, 1);
    _box(9, 9, 21, 3, 0xFF458CE5, 1);
    for (final y in const [14.0, 20.0, 26.0, 32.0]) {
      _box(32, y, 3, 4, 0xFFE2F6FF, .5);
      _box(13, y, 5, 4, 0xFF3477C9, .5);
      if (y < 32) {
        _box(22, y, 4, 4, 0xFF3477C9, .5);
        _box(10, y + 2, 10, 3, 0xFFF0FAFF, .5);
        _box(9, y + 4, 12, 1.5, 0xFF438AD7, .5);
      }
    }
    _box(21, 33, 6, 6, 0xFF1B5598);
    _box(19, 32, 10, 2, 0xFF3984D7, .75);
    _box(20, 38, 8, 1.5, 0xFFE1F4FF, .5);
  }

  // Repeated peaks form one continuous roof over adjoining entrances.
  void _roof(
    double x,
    double y,
    double width,
    double rise,
    int walls,
    int tiles, {
    int count = 1,
    double thickness = 3,
  }) {
    final path = Path()..moveTo(x, y);
    for (var i = 0; i < count; i++) {
      path
        ..lineTo(x + width * (i + .5), y - rise)
        ..lineTo(x + width * (i + 1), y);
    }
    canvas.drawPath(path, _paint..color = Color(walls));
    canvas.drawPath(
      path,
      Paint()
        ..color = Color(tiles)
        ..strokeWidth = thickness
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );
  }

  void _cottage() {
    _base(0xFFE0F6ED, 0xFF173B33, 0xFF6FB89B);
    const walls = 0xFF96E4BE;
    _box(25, 11, 4, 9, 0xFF2EA580, .8);
    _box(9, 21, 22, 18, walls);
    _box(28, 23, 3, 16, 0xFF67CC9F);
    _roof(6, 23, 28, 12, walls, 0xFF168568, thickness: 4);
    _disc(20, 20, 2, 0xFF188369);
    _box(12, 26, 7, 7, 0xFF238D7A, .8);
    _box(15, 26, 1, 7, walls);
    _box(11, 33, 9, 1.5, 0xFFE8FFF4, .5);
    _box(22, 26, 5, 13, 0xFF146A59, 1);
    _disc(25.5, 33, .8, 0xFFFFDA82);
    _box(36, 30, 2, 9, 0xFF388065);
    _box(32, 18, 10, 16, 0xFF2BAB70, 5);
    _box(32, 18, 7, 13, 0xFF6FCE79, 3.5);
  }

  void _terrace() {
    _base(0xFFFFF0DE, 0xFF472F24, 0xFFD39965);
    const walls = 0xFFFFD18B;
    _box(6, 21, 36, 18, walls);
    _box(18, 21, 12, 18, 0xFFFFB363);
    _roof(6, 21, 12, 7, walls, 0xFFDA6528, count: 3);
    for (final x in const [6.0, 18.0, 30.0]) {
      _box(x + 11, 22, 1, 17, 0xFFEA9149);
      _box(x + 2, 23, 3, 4, 0xFFC56936, .5);
      _box(x + 7, 23, 3, 4, 0xFFC56936, .5);
      _box(x + 3.5, 30, 5, 9, 0xFF9F4829, .5);
      _box(x + 2, 29, 8, 2, 0xFFED8535, .75);
      _box(x + 5, 32, 2, 2, 0xFFFFDB99, .5);
    }
  }

  void _neutral() {
    _base(0xFFEBEFF6, 0xFF283343, 0xFF92A6BD);
    const walls = 0xFFB7C9DF;
    _box(11, 22, 26, 17, walls);
    _box(33, 22, 4, 17, 0xFF93ABC5);
    _roof(8, 23, 32, 12, walls, 0xFF647F9E, thickness: 4);
    _box(15, 26, 5, 6, 0xFF617D9C, .8);
    _box(23, 26, 7, 13, 0xFF526D8D, 1);
    _box(21, 38, 11, 1.5, 0xFFDEEAF6, .5);
  }
}
