import 'package:universal_io/universal_io.dart';

bool isSocketException(Object? error) => error is SocketException;
bool isHandshakeException(Object? error) => error is HandshakeException;
bool isHttpException(Object? error) => error is HttpException;
Object createOfflineException(String message) => SocketException(message);
