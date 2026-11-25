import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'secure_http.dart';

WebSocketChannel connectWebSocket(
  Uri uri, {
  Duration connectionTimeout = const Duration(seconds: 15),
}) {
  final wsClient = SecureHttp.createClient(
    connectionTimeout: connectionTimeout,
  );
  return IOWebSocketChannel.connect(uri, customClient: wsClient);
}
