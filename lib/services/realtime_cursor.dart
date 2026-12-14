import 'package:shared_preferences/shared_preferences.dart';

Future<String?> readCursor(String key) async =>
    (await SharedPreferences.getInstance()).getString(key);

Future<bool> saveCursor(String key, String value) async =>
    (await SharedPreferences.getInstance()).setString(key, value);
