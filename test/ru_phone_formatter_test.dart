import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/utils/ru_phone_formatter.dart';

TextEditingValue _apply(
  RuPhoneInputFormatter fmt,
  String oldText,
  String newText,
) {
  return fmt.formatEditUpdate(
    TextEditingValue(
      text: oldText,
      selection: TextSelection.collapsed(offset: oldText.length),
    ),
    TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: newText.length),
    ),
  );
}

void main() {
  const fmt = RuPhoneInputFormatter();

  test('RuPhoneInputFormatter: 9882088888 -> +7 (988) 208-88-88', () {
    // Посимвольный ввод начиная с 9
    var val = const TextEditingValue();
    for (final ch in '9882088888'.split('')) {
      val = _apply(fmt, val.text, '${val.text}$ch');
    }
    expect(val.text, '+7 (988) 208-88-88');

    // Вставка целиком 10 цифр
    final pasted = _apply(fmt, '', '9882088888');
    expect(pasted.text, '+7 (988) 208-88-88');
    expect(normalizeRuPhoneForApi(pasted.text), '+79882088888');
  });

  test('RuPhoneInputFormatter: 89888888888 -> +7 (988) 888-88-88 (замена 8 на +7)', () {
    // Посимвольный ввод начиная с 8
    var val = const TextEditingValue();
    for (final ch in '89888888888'.split('')) {
      val = _apply(fmt, val.text, '${val.text}$ch');
    }
    expect(val.text, '+7 (988) 888-88-88');

    // Вставка целиком 11 цифр с ведущей 8
    expect(_apply(fmt, '', '89888888888').text, '+7 (988) 888-88-88');
    // Вставка 89888888888 поверх уже стоящего "+7"
    expect(_apply(fmt, '+7', '+789888888888').text, '+7 (988) 888-88-88');
    // Вставка с ведущей 7 и +7
    expect(_apply(fmt, '', '79888888888').text, '+7 (988) 888-88-88');
    expect(_apply(fmt, '', '+7 988 888-88-88').text, '+7 (988) 888-88-88');
  });

  test('RuPhoneInputFormatter: Backspace свободно удаляет до пустой строки', () {
    var text = '+7 (988) 208-88-88';
    for (var i = 0; i < 20 && text.isNotEmpty; i++) {
      final res = _apply(fmt, text, text.substring(0, text.length - 1));
      expect(res.text.length, lessThan(text.length), reason: 'stuck on "$text"');
      text = res.text;
    }
    expect(text, '');
  });

  test('normalizeRuPhoneForApi & validateRuPhoneOptional', () {
    expect(normalizeRuPhoneForApi('+7 (988) 208-88-88'), '+79882088888');
    expect(normalizeRuPhoneForApi('89882088888'), '+79882088888');
    expect(normalizeRuPhoneForApi('9882088888'), '+79882088888');
    expect(normalizeRuPhoneForApi(''), isNull);
    expect(validateRuPhoneOptional(''), isNull);
    expect(validateRuPhoneOptional('+7 (988) 208-88-88'), isNull);
    expect(validateRuPhoneOptional('+7 (988) 20'), isNotNull);
  });

  testWidgets('TextField с RuPhoneInputFormatter форматирует ввод на лету', (
    tester,
  ) async {
    final ctrl = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(
            controller: ctrl,
            inputFormatters: const [RuPhoneInputFormatter()],
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), '9882088888');
    expect(ctrl.text, '+7 (988) 208-88-88');

    await tester.enterText(find.byType(TextField), '89888888888');
    expect(ctrl.text, '+7 (988) 888-88-88');
  });
}
