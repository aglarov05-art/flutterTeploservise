import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../utils/import_registry_name.dart';

/// Название задаётся для конкретной загрузки и не входит в профиль импорта.
class RegistryNameField extends StatelessWidget {
  const RegistryNameField({
    super.key,
    required this.controller,
    required this.fileName,
    required this.enabled,
    required this.onChanged,
    this.isBundle = false,
  });

  final TextEditingController controller;
  final String fileName;
  final bool enabled;
  final bool isBundle;
  final VoidCallback onChanged;

  String get _defaultNameHint => isBundle
      ? 'Без названия используем имя каждого файла. При сверке без записи реестр не создаётся.'
      : 'По умолчанию используем имя файла без расширения.';

  @override
  Widget build(BuildContext context) => TextField(
    key: const ValueKey('import_registry_name'),
    controller: controller,
    enabled: enabled,
    textInputAction: TextInputAction.done,
    maxLength: importRegistryNameLimit,
    inputFormatters: [
      FilteringTextInputFormatter.deny(
        importRegistryNameBreaks,
        replacementString: ' ',
      ),
      LengthLimitingTextInputFormatter(importRegistryNameLimit),
      // Сервер считает символы Unicode, включая составные эмодзи.
      TextInputFormatter.withFunction(
        (oldValue, newValue) =>
            newValue.text.runes.length <= importRegistryNameLimit
            ? newValue
            : oldValue,
      ),
    ],
    onChanged: (_) => onChanged(),
    decoration: InputDecoration(
      labelText: 'Название реестра',
      floatingLabelBehavior: FloatingLabelBehavior.always,
      hintText: isBundle
          ? 'Общее название для пакета'
          : p.basenameWithoutExtension(fileName),
      helperText:
          '$_defaultNameHint Одинаковое название объединяет загрузки без дублей. '
          'Отчёт — «Загруженные реестры».',
      helperMaxLines: 12,
      isDense: true,
      border: const OutlineInputBorder(),
    ),
  );
}
