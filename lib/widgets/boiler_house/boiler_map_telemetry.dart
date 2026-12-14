import 'package:flutter/material.dart';

import '../../models/telemetry_models.dart';

/// Общая строка для слоя карты и отдельной плашки в карточке.
String mapTelemetryCaption(TelemetryOverviewModel reading) {
  if (!reading.isLive) return reading.sourceLabel;
  final status = switch (reading.overallStatus) {
    'critical' => 'Критично',
    'alarm' => 'Авария',
    'warning' => 'Внимание',
    'normal' || 'ok' => 'Норма',
    _ => 'Нет связи',
  };
  final temperature = reading.supplyTempC;
  return temperature == null
      ? status
      : '${TelemetryFormat.numRu(temperature)}° · $status';
}

class BoilerMapTelemetryChip extends StatelessWidget {
  const BoilerMapTelemetryChip({super.key, required this.reading});

  final TelemetryOverviewModel reading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = TelemetryFormat.statusColor(
      reading.isLive ? reading.overallStatus : 'offline',
      theme.brightness,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withAlpha(242),
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 7),
        child: Text(
          mapTelemetryCaption(reading),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.colorScheme.onSurface,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
