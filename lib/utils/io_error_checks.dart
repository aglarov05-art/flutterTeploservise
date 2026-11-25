import 'io_error_checks_io.dart'
    if (dart.library.js_interop) 'io_error_checks_web.dart' as impl;

bool isSocketException(Object? error) => impl.isSocketException(error);
bool isHandshakeException(Object? error) => impl.isHandshakeException(error);
bool isHttpException(Object? error) => impl.isHttpException(error);
Object createOfflineException(String message) =>
    impl.createOfflineException(message);
