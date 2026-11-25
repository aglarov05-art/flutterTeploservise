import 'package:web_socket_channel/web_socket_channel.dart';
import 'ws_connector_io.dart'
    if (dart.library.js_interop) 'ws_connector_web.dart' as impl;

WebSocketChannel connectWebSocket(
  Uri uri, {
  Duration connectionTimeout = const Duration(seconds: 15),
}) =>
    impl.connectWebSocket(uri, connectionTimeout: connectionTimeout);
