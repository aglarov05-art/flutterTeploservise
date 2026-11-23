import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';

void main() {
  test('gisImportAllowedExtensions разрешает выбор zip-архивов ГИС без распаковки', () {
    expect(gisImportAllowedExtensions, containsAll(['xlsx', 'xlsm', 'zip']));
  });
}
