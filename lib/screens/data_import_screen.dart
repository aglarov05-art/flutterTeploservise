import 'package:flutter/material.dart';

import '../models/import_policy_models.dart';
import 'import_center/import_center_screen.dart';

/// Импорт данных из выгрузок прежней системы (`boilerhouses.json` / ZIP дамп).
///
/// Делегирует в единый [ImportCenterScreen] на вкладке «Миграция / Прежняя БД».
class DataImportScreen extends StatelessWidget {
  const DataImportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const ImportCenterScreen(
      initialScenario: ImportScenario.legacyMigration,
      customTitle: 'Перенос из старой системы',
    );
  }
}
