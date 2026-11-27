import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/server_reachability_service.dart';

final connectivityProvider = StreamProvider<List<ConnectivityResult>>((ref) async* {
  final connectivity = Connectivity();
  try {
    yield await connectivity.checkConnectivity();
  } catch (_) {
    // В тестах без platform channel плагин connectivity_plus недоступен.
  }
  try {
    yield* connectivity.onConnectivityChanged;
  } catch (_) {
    // В тестах без platform channel поток может бросать MissingPluginException.
  }
});

/// Нет ни одного сетевого интерфейса (авиарежим, Wi-Fi и сотовая выключены).
final noNetworkInterfaceProvider = Provider<bool>((ref) {
  final result = ref.watch(connectivityProvider).value;
  if (result == null) return false;
  return result.contains(ConnectivityResult.none) || result.isEmpty;
});

/// Сеть есть, но сервер не отвечает (плохая связь, captive-портал,
/// бэкенд недоступен). См. [ServerReachabilityNotifier].
final serverUnreachableProvider = Provider<bool>((ref) {
  return ref.watch(serverReachabilityProvider) == ServerReachability.unreachable;
});

/// Приложение работает в offline-режиме.
///
/// Раньше это было только «нет сетевого интерфейса», и при Wi-Fi без
/// интернета или лежащем сервере приложение считало себя онлайн: запросы
/// падали с ошибкой вместо сохранения в offline-очередь.
final isOfflineProvider = Provider<bool>((ref) {
  return ref.watch(noNetworkInterfaceProvider) ||
      ref.watch(serverUnreachableProvider);
});

/// Трёхуровневый статус подключения с учётом и системной сети, и ping-пробы.
final effectiveConnectionStatusProvider = Provider<ConnectionStatus>((ref) {
  if (ref.watch(noNetworkInterfaceProvider)) {
    return ConnectionStatus.offline;
  }
  return ref.watch(connectionStatusProvider);
});
