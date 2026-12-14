import 'package:flutter/material.dart';

import '../../../models/telemetry_models.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

/// Учебная топология со слайда 4. Не добавляет фиктивные узлы в ГИС.
/// Данные в подписи относятся к выходу источника, а не к точкам у домов.
class TwinTrainingNetwork extends StatefulWidget {
  const TwinTrainingNetwork({super.key, required this.latest});

  final BoilerTelemetryLatestModel latest;

  @override
  State<TwinTrainingNetwork> createState() => _TwinTrainingNetworkState();
}

class _TwinTrainingNetworkState extends State<TwinTrainingNetwork> {
  int _selected = 0;

  @override
  Widget build(BuildContext context) {
    final frame = widget.latest;
    if (frame.source != 'simulator') return const SizedBox.shrink();

    final theme = Theme.of(context);
    final supply = AppTheme.orange(context);
    final back = AppTheme.accent(context);
    final color = TelemetryFormat.statusColor(
      frame.overallStatus,
      theme.brightness,
    );
    final temps = [
      frame.supplyTempC,
      frame.returnTempC,
    ].map((t) => t == null ? '—' : '${TelemetryFormat.numRu(t)}°').join(' / ');
    final power = frame.thermalPowerGcalH == null
        ? '—'
        : '${TelemetryFormat.numRu(frame.thermalPowerGcalH)} Гкал/ч';

    return IosGlassCard(
      key: const ValueKey('training_heat_network'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text(
                'Учебная теплосеть · 1,5 км',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Text('4 тепловые камеры · 3 потребителя'),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Котлов в модели — ${frame.boilers.length}, сетевых насосов — ${frame.networkPumps.length}',
          ),
          LayoutBuilder(
            builder: (context, box) {
              final width = box.maxWidth;
              const height = 162.0;
              final compact = width < 500;
              final source = Offset(22, height / 2);
              final end = width - 24;
              final length = end - source.dx;
              final chambers = [
                for (final x in [.18, .36, .54, .72])
                  Offset(source.dx + x * length, source.dy),
              ];
              final consumers = [
                for (final y in [28.0, height / 2, height - 28]) Offset(end, y),
              ];
              return SizedBox(
                height: height,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _TrainingPipesPainter(
                          source: source,
                          junction: chambers.last,
                          consumers: consumers,
                          selected: _selected,
                          supply: supply,
                          back: back,
                        ),
                      ),
                    ),
                    Positioned(
                      left: source.dx - 20,
                      top: source.dy - 20,
                      child: IosSquircleIcon(
                        icon: Icons.local_fire_department_rounded,
                        color: color,
                        size: 40,
                      ),
                    ),
                    for (int i = 0; i < chambers.length; i++)
                      Positioned(
                        left: chambers[i].dx - 15,
                        top: chambers[i].dy - 15,
                        child: CircleAvatar(
                          radius: 15,
                          backgroundColor: theme.colorScheme.surface,
                          foregroundColor: theme.colorScheme.onSurface,
                          child: Text(
                            'ТК${i + 1}',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    for (int i = 0; i < consumers.length; i++)
                      Positioned(
                        left: consumers[i].dx - 23,
                        top: consumers[i].dy - 23,
                        child: IconButton.filledTonal(
                          key: ValueKey('training_consumer_${i + 1}'),
                          tooltip: 'Потребитель ${i + 1}',
                          isSelected: i == _selected,
                          selectedIcon: const Icon(Icons.apartment_rounded),
                          icon: const Icon(Icons.apartment_outlined),
                          onPressed: () => setState(() => _selected = i),
                        ),
                      ),
                    Positioned(
                      left: 0,
                      top: 8,
                      child: Text(
                        compact
                            ? 'Подача / обратка'
                            : 'Подача / обратка у источника',
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                    Positioned(
                      left: 0,
                      top: 25,
                      child: Text(temps, style: theme.textTheme.titleSmall),
                    ),
                    Positioned(
                      left: 0,
                      bottom: 9,
                      child: Text(
                        'Отпуск котельной · $power',
                        style: theme.textTheme.labelMedium,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          Text(
            'Котельная → ТК1–ТК4 → потребитель ${_selected + 1}',
            style: theme.textTheme.labelLarge,
          ),
          Text(
            'Выберите здание, чтобы увидеть его ветку. Показания относятся к котельной.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _TrainingPipesPainter extends CustomPainter {
  const _TrainingPipesPainter({
    required this.source,
    required this.junction,
    required this.consumers,
    required this.selected,
    required this.supply,
    required this.back,
  });

  final Offset source;
  final Offset junction;
  final List<Offset> consumers;
  final int selected;
  final Color supply;
  final Color back;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (color, delta) in [(supply, -3.0), (back, 3.0)]) {
      final brush = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeJoin = StrokeJoin.round;
      final shift = Offset(0, delta);
      brush.color = color;
      canvas.drawLine(source + shift, junction + shift, brush);
      for (final i in [
        ...consumers.asMap().keys.where((n) => n != selected),
        selected,
      ]) {
        final to = consumers[i];
        brush.color = i == selected ? color : color.withAlpha(62);
        canvas.drawPath(
          Path()
            ..moveTo(junction.dx, junction.dy + delta)
            ..lineTo(junction.dx + (to.dx - junction.dx) / 2, to.dy + delta)
            ..lineTo(to.dx, to.dy + delta),
          brush,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_TrainingPipesPainter oldDelegate) =>
      oldDelegate.selected != selected ||
      oldDelegate.supply != supply ||
      oldDelegate.back != back ||
      oldDelegate.junction != junction;
}
