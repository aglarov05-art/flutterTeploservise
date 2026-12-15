import 'package:flutter/material.dart';

import '../models/import_policy_models.dart';
import 'import_center/import_center_screen.dart';

/// Экран импорта XLS/XLSX с лицевыми счетами и платёжными документами.
///
/// Делегирует в единый [ImportCenterScreen] на Шаге 4 («Начисления и оплаты XLS»)
/// с сохранением кнопки истории (`GET /api/v1/import/history`) в AppBar.
class ImportXlsScreen extends StatelessWidget {
  const ImportXlsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const ImportCenterScreen(
      initialScenario: ImportScenario.billingXls,
      customTitle: 'Импорт начислений XLS',
    );
  }
}
