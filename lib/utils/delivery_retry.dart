import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';

// The server retains keys for seven days. Leave a margin for clock skew.
const automaticReplayWindow = Duration(days: 6);
const expiredReplayMessage =
    'Срок проверки отправки истёк. Сверьте запись с сервером перед повторным созданием.';

/// Successful mutation whose original response was too large to replay.
bool alreadyCommitted(Object error) {
  if (error is! DioException || error.response?.statusCode != 409) return false;
  final data = error.response?.data;
  return data is Map && data['code'] == 'already_committed';
}

/// Retry-After on 409 means another request with our key is still running.
/// A plain 409 is a version conflict and needs explicit review.
Duration? retryAfter(Object error) {
  if (error is! DioException ||
      !const {409, 429, 503}.contains(error.response?.statusCode)) {
    return null;
  }
  final header = error.response?.headers['retry-after']?.firstOrNull?.trim();
  if (header == null || header.isEmpty) return null;
  return Duration(seconds: (int.tryParse(header) ?? 3).clamp(1, 3600));
}

Duration retryPause(int attempt) {
  final seconds = min(300, 1 << attempt.clamp(1, 9));
  return Duration(seconds: seconds ~/ 2 + Random().nextInt(seconds ~/ 2 + 1));
}

Future<bool> serverStillReachable(Future<bool> Function()? probe) async {
  if (probe == null) return false;
  try {
    return await probe().timeout(
      const Duration(seconds: 4),
      onTimeout: () => false,
    );
  } catch (_) {
    return false;
  }
}

/// One timer per session. A new local edit takes priority over a delayed retry.
class DeliveryWakeup {
  Timer? _timer;
  DateTime? _deadline;

  void schedule(Duration delay, Future<int> Function() send) {
    final at = DateTime.now().add(delay);
    if (_deadline != null && !_deadline!.isAfter(at)) return;
    cancel();
    _deadline = at;
    _timer = Timer(delay, () {
      _deadline = null;
      unawaited(send());
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _deadline = null;
  }
}
