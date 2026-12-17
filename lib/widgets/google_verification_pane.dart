import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../services/incident_ai_reply_service.dart';

class GoogleVerificationPane extends StatefulWidget {
  const GoogleVerificationPane(this.frame, {super.key});

  final IncidentAiVerificationFrame frame;

  @override
  State<GoogleVerificationPane> createState() => _GoogleVerificationPaneState();
}

class _GoogleVerificationPaneState extends State<GoogleVerificationPane> {
  ({IncidentAiVerificationFrame frame, ui.Image image})? _shown;
  bool _failed = false;
  void Function(double, double)? _lastTap;

  @override
  void initState() {
    super.initState();
    _decode(widget.frame);
  }

  @override
  void didUpdateWidget(GoogleVerificationPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.frame;
    if (next == oldWidget.frame) return;
    final shown = _shown;
    // После нажатия та же картинка может получить другую версию.
    if (shown != null && listEquals(shown.frame.image, next.image)) {
      _shown = (frame: next, image: shown.image);
      return;
    }
    _decode(next);
  }

  void _decode(IncidentAiVerificationFrame frame) {
    // Пока готовится новый кадр, сохраняем старую картинку с её размерами.
    // Задание не должно попадать в общий ImageCache.
    decodeImageFromList(frame.image).then(
      (image) => _show(frame, image),
      onError: (Object _) => _show(frame, null),
    );
  }

  void _show(IncidentAiVerificationFrame frame, ui.Image? image) {
    if (!mounted || frame != widget.frame) {
      image?.dispose();
      return;
    }
    final previous = _shown;
    setState(() {
      _shown = image == null ? null : (frame: frame, image: image);
      _failed = image == null;
    });
    previous?.image.dispose();
  }

  @override
  void dispose() {
    _shown?.image.dispose();
    super.dispose();
  }

  Widget _buildImage(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final shown = _shown!;
    final tap = shown.frame.tap;
    bool available() => tap != _lastTap && tap == widget.frame.tap;
    return MouseRegion(
      // Сохраняем жест при перерисовке, сбрасываем при смене задания.
      key: ObjectKey(tap),
      cursor: available() ? SystemMouseCursors.click : SystemMouseCursors.wait,
      child: GestureDetector(
        key: const Key('incident_ai_verification_image'),
        onTapUp: (details) {
          final point = details.localPosition;
          if (!available() || !size.contains(point)) return;
          setState(() => _lastTap = tap);
          tap(point.dx / size.width, point.dy / size.height);
        },
        child: RawImage(image: shown.image, fit: BoxFit.fill),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final frame = _shown?.frame ?? widget.frame;
    final text = Theme.of(context).textTheme;
    return Column(
      children: [
        Semantics(
          header: true,
          liveRegion: true,
          child: Text('Проверка Pulse AI', style: text.titleMedium),
        ),
        const SizedBox(height: 4),
        Text(
          'Выполните задание на изображении. Время ограничено. '
          'Входить в аккаунт не нужно.',
          style: text.bodySmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 12),
        if (_failed)
          const Text('Не удалось показать задание для проверки.')
        else
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: frame.width.toDouble().clamp(0, 400),
                maxHeight: (MediaQuery.sizeOf(context).height - 230).clamp(
                  350,
                  580,
                ),
              ),
              child: AspectRatio(
                aspectRatio: frame.width / frame.height,
                child: _shown == null
                    ? const Center(child: CircularProgressIndicator())
                    : LayoutBuilder(builder: _buildImage),
              ),
            ),
          ),
      ],
    );
  }
}
