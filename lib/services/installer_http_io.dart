import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:universal_io/universal_io.dart';

// Используем системные корни и стандартную проверку сертификатов даже при
// установленном в debug глобальном SecureHttpOverrides.
class _SystemHttp extends HttpOverrides {}

HttpClient createInstallerHttpClient() =>
    _SystemHttp().createHttpClient(SecurityContext(withTrustedRoots: true));

void configureInstallerTls(Dio client) {
  client.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: createInstallerHttpClient,
  );
}
