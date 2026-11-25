bool isSocketException(Object? error) => false;
bool isHandshakeException(Object? error) => false;
bool isHttpException(Object? error) => false;
Object createOfflineException(String message) => Exception(message);
