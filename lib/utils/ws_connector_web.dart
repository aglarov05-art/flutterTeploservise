import 'package:web_socket_channel/web_socket_channel.dart';

WebSocketChannel connectWebSocket(
  Uri uri, {
  Duration connectionTimeout = const Duration(seconds: 15),
}) {
  return WebSocketChannel.connect(uri);
}
