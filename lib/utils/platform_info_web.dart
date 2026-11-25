String get pathSeparator => '/';
String get localHostname => 'Web Browser';
String get operatingSystem => 'web';
String get operatingSystemVersion => 'browser';
String? environment(String key) => null;

bool directoryExistsSync(String path) => false;
bool fileExistsSync(String path) => false;
Future<bool> fileExists(String path) async => false;
Future<int?> fileLength(String path) async => null;
Future<void> deleteFileIfExists(String path) async {}
Future<void> revealFileInExplorer(String path) async {}
Future<void> openFolderNative(String path) async {}
void initGlobalHttpOverrides() {}
Future<void> initMacOsWindow() async {}
