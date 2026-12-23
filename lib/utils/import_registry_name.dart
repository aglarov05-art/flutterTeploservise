const importRegistryNameLimit = 140;
final importRegistryNameBreaks = RegExp(r'[\x00-\x1f\x7f\u2028\u2029]+');

/// Пустое имя не передаём. Для загрузки из файла сервер использует его имя.
String? importRegistryName(String? value) {
  final name = value?.trim();
  if (name == null || name.isEmpty) return null;
  if (name.runes.length > importRegistryNameLimit ||
      name.contains(importRegistryNameBreaks)) {
    throw ArgumentError(
      'Название реестра должно быть в одну строку до $importRegistryNameLimit символов',
    );
  }
  return name;
}
