import 'package:flutter/material.dart';

import '../models/import_policy_models.dart';
import 'import_center/import_center_screen.dart';

/// Массовое заполнение данных из выгрузок личного кабинета ГИС ЖКХ.
///
/// Делегирует в единый [ImportCenterScreen] на шаге выгрузок портала
/// (сохраняет прежний конструктор, ValueKey кнопок и переход в сверку адресов).
class GisTransferScreen extends StatelessWidget {
  const GisTransferScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const ImportCenterScreen(
      initialScenario: ImportScenario.gisPortalBundle,
      lockedSingleScenario: true,
      customTitle: 'Массовое заполнение данных',
    );
  }
}
