import 'package:flutter/material.dart';
import '../ios_ui.dart';

/// The subject of a letter is independent of its workflow status or deadline.
class AppealTopic extends StatelessWidget {
  const AppealTopic(this.topic, {super.key});

  final String topic;

  @override
  Widget build(BuildContext context) {
    final icon = switch (topic) {
      'Теплоснабжение' => Icons.thermostat_rounded,
      'Вода и канализация' => Icons.water_drop_outlined,
      'Начисления и платежи' => Icons.receipt_long_outlined,
      'Приборы учёта' => Icons.speed_rounded,
      'Электроснабжение' => Icons.electric_bolt_outlined,
      'Обслуживание дома' => Icons.home_repair_service_outlined,
      'Уборка и благоустройство' => Icons.park_outlined,
      'Документы и справки' => Icons.description_outlined,
      _ => Icons.label_outline_rounded,
    };
    return IosStatusPill(
      label: topic,
      icon: icon,
      color: Theme.of(context).colorScheme.primary,
      maxLines: null,
    );
  }
}
