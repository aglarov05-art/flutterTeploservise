import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:record/record.dart';

// Create an OS recording session only after a deliberate press on the microphone.
final pulseRecorderFactory = Provider<AudioRecorder Function()>(
  (_) => AudioRecorder.new,
);

/// One recording. No temporary file or persistent audio buffer.
class PulseMicrophone {
  PulseMicrophone(this._recorder);

  static const seconds = 30;
  static const _sampleRate = 16000;
  static const _bytesPerSecond = _sampleRate * 2;
  static const _capacity = seconds * _bytesPerSecond;
  static const _config = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: _sampleRate,
    numChannels: 1,
  );
  final AudioRecorder _recorder;
  final _stop = Completer<void>();
  bool _cancelled = false;

  void stop() {
    if (!_stop.isCompleted) _stop.complete();
  }

  void cancel() {
    _cancelled = true;
    stop();
  }

  Future<PlatformFile?> record(void Function(int) onSeconds) async {
    Timer? timer;
    StreamSubscription<Uint8List>? subscription;
    var streamDone = false;
    try {
      if (!await _recorder.hasPermission()) {
        throw const FormatException(
          'Разрешите доступ к микрофону в настройках устройства или браузера.',
        );
      }
      if (_cancelled) return null;
      final stream = await _recorder.startStream(_config);
      if (_cancelled) return null;
      final pcm = BytesBuilder();
      subscription = stream.listen(
        (bytes) {
          if (_cancelled) return;
          final left = _capacity - pcm.length;
          if (left > 0) {
            pcm.add(
              bytes.length <= left
                  ? bytes
                  : Uint8List.sublistView(bytes, 0, left),
            );
          }
          if (pcm.length == _capacity) stop();
        },
        onError: (Object error) {
          if (!_stop.isCompleted) _stop.completeError(error);
        },
        onDone: () {
          streamDone = true;
          stop();
        },
      );
      onSeconds(0);
      timer = Timer.periodic(const Duration(seconds: 1), (tick) {
        if (tick.tick >= seconds) {
          stop();
        } else {
          onSeconds(tick.tick);
        }
      });
      await _stop.future;
      timer.cancel();
      // stop() closes the stream after the last buffers have been delivered.
      await _recorder.stop();
      if (_cancelled) return null;
      if (pcm.length < 2) {
        throw const FormatException(
          'Запись пуста. Проверьте микрофон и повторите.',
        );
      }
      final wav = _wav(pcm.takeBytes());
      return PlatformFile(name: 'voice.wav', size: wav.length, bytes: wav);
    } finally {
      timer?.cancel();
      try {
        if (!streamDone) await subscription?.cancel();
      } finally {
        await _recorder.dispose();
      }
    }
  }

  static Uint8List _wav(Uint8List pcm) {
    final size = pcm.length - pcm.length % 2;
    final wav = Uint8List(44 + size)
      ..setAll(0, 'RIFF'.codeUnits)
      ..setAll(8, 'WAVEfmt '.codeUnits)
      ..setAll(36, 'data'.codeUnits)
      ..setRange(44, 44 + size, pcm);
    ByteData.sublistView(wav)
      ..setUint32(4, size + 36, Endian.little)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little) // Linear PCM
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, _sampleRate, Endian.little)
      ..setUint32(28, _bytesPerSecond, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(40, size, Endian.little);
    return wav;
  }
}
