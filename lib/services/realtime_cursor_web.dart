import 'package:web/web.dart' as web;

// A shared localStorage position could acknowledge work on behalf of another
// tab. sessionStorage survives a page reload and is independent per tab.
final _memory = <String, String>{};

Future<String?> readCursor(String key) async {
  if (_memory.containsKey(key)) return _memory[key];
  try {
    return web.window.sessionStorage.getItem(key);
  } catch (_) {
    return null;
  }
}

Future<bool> saveCursor(String key, String value) async {
  _memory[key] = value;
  try {
    web.window.sessionStorage.setItem(key, value);
  } catch (_) {
    // A tab with storage disabled will resynchronise from scratch after reload.
  }
  return true;
}
