import 'dart:ffi';
import 'dart:isolate';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:universal_io/universal_io.dart';
import 'package:window_manager/window_manager.dart';
import 'secure_http.dart';

String get pathSeparator => Platform.pathSeparator;
String get localHostname => Platform.localHostname;
String get operatingSystem => Platform.operatingSystem;
String get operatingSystemVersion => Platform.operatingSystemVersion;
String? environment(String key) => Platform.environment[key];

bool directoryExistsSync(String path) {
  try {
    return Directory(path).existsSync();
  } catch (_) {
    return false;
  }
}

bool fileExistsSync(String path) {
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

Future<bool> fileExists(String path) async {
  try {
    return await File(path).exists();
  } catch (_) {
    return false;
  }
}

Future<int?> fileLength(String path) async {
  try {
    return await File(path).length();
  } catch (_) {
    return null;
  }
}

Future<void> deleteFileIfExists(String path) async {
  try {
    final f = File(path);
    if (await f.exists()) {
      await f.delete();
    }
  } catch (_) {}
}

/// Нормализует путь Windows для Win32 Shell API и `explorer.exe`:
/// прямые слэши → обратные, схлопывает дубли, сохраняет UNC-префикс `\\`,
/// убирает хвостовой `\` (кроме корня диска `C:\`).
@visibleForTesting
String normalizeWindowsPath(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return '';
  final withBackslashes = trimmed.replaceAll('/', '\\');
  var normalized = p.windows.normalize(withBackslashes);
  if (normalized.length > 3 && normalized.endsWith('\\')) {
    normalized = normalized.replaceFirst(RegExp(r'\\+$'), '');
  }
  return normalized;
}

/// Аргументы fallback-запуска `explorer.exe` без оборачивания `/select,`
/// в кавычки (иначе при пробелах в пути `explorer.exe` открывает «Документы»).
/// Если файл не существует или имя содержит запятую (ломает парсер
/// `explorer.exe`), открываем родительскую папку.
@visibleForTesting
List<String> windowsRevealExplorerArgs(
  String normalizedPath, {
  required bool fileExists,
}) {
  if (fileExists && !normalizedPath.contains(',')) {
    return ['/select,', normalizedPath];
  }
  final parent = p.windows.dirname(normalizedPath);
  if (parent.isNotEmpty && parent != '.') {
    return [normalizeWindowsPath(parent)];
  }
  return [normalizedPath];
}

// Win32 COM / Shell API: `SHOpenFolderAndSelectItems` корректно выделяет файл
// с пробелами, кириллицей, запятыми и спецсимволами (`&`, `%`, `№`) и не
// зависит от экранирования командной строки `explorer.exe`.
const int _coInitApartmentThreaded = 0x2;
const int _coInitDisableOle1Dde = 0x4;
const int _sOk = 0;
const int _sFalse = 1;
const int _rpcEChangedMode = -2147417850; // 0x80010106

typedef _CoInitNative = Int32 Function(Pointer<Void>, Uint32);
typedef _CoInitDart = int Function(Pointer<Void>, int);
typedef _CoUninitNative = Void Function();
typedef _CoUninitDart = void Function();
typedef _CoTaskMemAllocNative = Pointer<Void> Function(Size);
typedef _CoTaskMemAllocDart = Pointer<Void> Function(int);
typedef _CoTaskMemFreeNative = Void Function(Pointer<Void>);
typedef _CoTaskMemFreeDart = void Function(Pointer<Void>);
typedef _IlCreateFromPathWNative = Pointer<Void> Function(Pointer<Uint16>);
typedef _IlCreateFromPathWDart = Pointer<Void> Function(Pointer<Uint16>);
typedef _ShOpenFolderAndSelectItemsNative = Int32 Function(
  Pointer<Void>,
  Uint32,
  Pointer<Void>,
  Uint32,
);
typedef _ShOpenFolderAndSelectItemsDart = int Function(
  Pointer<Void>,
  int,
  Pointer<Void>,
  int,
);
typedef _IlFreeNative = Void Function(Pointer<Void>);
typedef _IlFreeDart = void Function(Pointer<Void>);

enum _Win32RevealResult { ok, changedMode, failed }

_Win32RevealResult _revealFileWin32Sync(String winPath) {
  try {
    final ole32 = DynamicLibrary.open('ole32.dll');
    final shell32 = DynamicLibrary.open('shell32.dll');

    final coInit = ole32.lookupFunction<_CoInitNative, _CoInitDart>(
      'CoInitializeEx',
    );
    final coUninit = ole32.lookupFunction<_CoUninitNative, _CoUninitDart>(
      'CoUninitialize',
    );
    final alloc =
        ole32.lookupFunction<_CoTaskMemAllocNative, _CoTaskMemAllocDart>(
      'CoTaskMemAlloc',
    );
    final free = ole32.lookupFunction<_CoTaskMemFreeNative, _CoTaskMemFreeDart>(
      'CoTaskMemFree',
    );
    final ilCreateFromPathW =
        shell32.lookupFunction<_IlCreateFromPathWNative, _IlCreateFromPathWDart>(
      'ILCreateFromPathW',
    );
    final shOpenFolderAndSelectItems = shell32.lookupFunction<
        _ShOpenFolderAndSelectItemsNative, _ShOpenFolderAndSelectItemsDart>(
      'SHOpenFolderAndSelectItems',
    );
    final ilFree = shell32.lookupFunction<_IlFreeNative, _IlFreeDart>('ILFree');

    final coHr = coInit(
      nullptr,
      _coInitApartmentThreaded | _coInitDisableOle1Dde,
    );
    if (coHr == _rpcEChangedMode) return _Win32RevealResult.changedMode;
    final shouldUninit = coHr == _sOk || coHr == _sFalse;
    if (coHr < 0) return _Win32RevealResult.failed;

    Pointer<Void> rawPtr = nullptr;
    Pointer<Void> pidl = nullptr;
    try {
      final units = winPath.codeUnits;
      rawPtr = alloc((units.length + 1) * 2);
      if (rawPtr == nullptr) return _Win32RevealResult.failed;
      final widePtr = rawPtr.cast<Uint16>();
      final buf = widePtr.asTypedList(units.length + 1);
      buf.setAll(0, units);
      buf[units.length] = 0;

      pidl = ilCreateFromPathW(widePtr);
      if (pidl == nullptr) return _Win32RevealResult.failed;

      // При cidl == 0 и apidl == nullptr Windows открывает родительскую папку
      // и выделяет элемент, на который указывает pidl.
      final hr = shOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
      return hr >= 0 ? _Win32RevealResult.ok : _Win32RevealResult.failed;
    } finally {
      if (pidl != nullptr) ilFree(pidl);
      if (rawPtr != nullptr) free(rawPtr);
      if (shouldUninit) coUninit();
    }
  } catch (_) {
    return _Win32RevealResult.failed;
  }
}

Future<void> revealFileInExplorer(String path) async {
  if (!Platform.isWindows) return;
  try {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    final absPath = File(trimmed).absolute.path;
    final winPath = normalizeWindowsPath(absPath);
    if (winPath.isEmpty) return;

    var res = _revealFileWin32Sync(winPath);
    if (res == _Win32RevealResult.changedMode) {
      res = await Isolate.run(() => _revealFileWin32Sync(winPath));
    }
    if (res == _Win32RevealResult.ok) return;

    final exists = await File(winPath).exists();
    final args = windowsRevealExplorerArgs(winPath, fileExists: exists);
    await Process.start(
      'explorer.exe',
      args,
      mode: ProcessStartMode.detached,
    );
  } catch (_) {}
}

Future<void> openFolderNative(String path) async {
  try {
    if (Platform.isWindows) {
      final trimmed = path.trim();
      if (trimmed.isEmpty) return;
      final winPath = normalizeWindowsPath(Directory(trimmed).absolute.path);
      if (winPath.isEmpty) return;
      await Process.start(
        'explorer.exe',
        [winPath],
        mode: ProcessStartMode.detached,
      );
    } else if (Platform.isMacOS) {
      await Process.start('open', [path], mode: ProcessStartMode.detached);
    }
  } catch (_) {}
}

void initGlobalHttpOverrides() {
  HttpOverrides.global = SecureHttpOverrides();
}

Future<void> initMacOsWindow() async {
  if (!Platform.isMacOS) return;
  await windowManager.ensureInitialized();
  windowManager.waitUntilReadyToShow(const WindowOptions(), () async {
    await windowManager.show();
    await windowManager.setHasShadow(true);
    await windowManager.focus();
  });
}
