import 'package:flutter/services.dart';

/// Ограничения из описаний перечня и фиксации работ ГИС ЖКХ.
enum GisWorkNumber {
  price(10, 4),
  volume(11, 3),
  total(20, 2),
  quantity(4, 0),
  factQuantity(2, 0);

  const GisWorkNumber(this.whole, this.fraction);
  final int whole;
  final int fraction;

  bool _fits(String text, {bool editing = false}) {
    final parts = text.split('.');
    if (parts.length > 2 || parts.first.length > whole) return false;
    if (!RegExp(r'^[0-9]+$').hasMatch(parts.first)) return false;
    if (parts.length == 1) return true;
    return fraction > 0 &&
        parts.last.length <= fraction &&
        (editing || parts.last.isNotEmpty) &&
        RegExp(r'^[0-9]*$').hasMatch(parts.last);
  }

  bool valid(String? raw) {
    final text = raw?.trim().replaceAll(',', '.') ?? '';
    return _fits(text) && (double.tryParse(text) ?? 0) > 0;
  }

  TextInputFormatter get formatter =>
      TextInputFormatter.withFunction((previous, next) {
        final text = next.text.replaceAll(',', '.');
        if (text.isEmpty || _fits(text, editing: true)) {
          return next.copyWith(text: text);
        }
        // Отвергаем изменение целиком, не склеивая цифры по сторонам запятой.
        return previous;
      });
}

bool gisWorkReady({
  String? price,
  String? volume,
  String? quantity,
  String? total,
  required bool report,
}) {
  final count = report ? GisWorkNumber.factQuantity : GisWorkNumber.quantity;
  if ((total ?? '').isNotEmpty) {
    return GisWorkNumber.total.valid(total) &&
        (price ?? '').isEmpty &&
        (volume ?? '').isEmpty &&
        ((quantity ?? '').isEmpty || count.valid(quantity));
  }
  return GisWorkNumber.price.valid(price) &&
      GisWorkNumber.volume.valid(volume) &&
      count.valid(quantity);
}
