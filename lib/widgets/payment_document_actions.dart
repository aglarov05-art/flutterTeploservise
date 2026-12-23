import 'package:flutter/material.dart';

import '../models/permission_key.dart';
import '../services/permission_service.dart';

enum DocumentAction {
  reconcile('Сверка по чекам', Icons.document_scanner_outlined),
  diagnostics('Диагностика', Icons.monitor_heart_outlined),
  offBalance('Снятые с баланса', Icons.inventory_2_outlined),
  cashier('Инструкция кассира', Icons.menu_book_outlined),
  accountant('Инструкция бухгалтера', Icons.library_books_outlined),
  export('Экспорт', Icons.ios_share_rounded),
  excel('Excel (.xlsx)', Icons.table_chart_outlined, 'excel'),
  pdf('PDF таблица', Icons.picture_as_pdf_outlined, 'pdf'),
  personal('Досудебное (личное)', Icons.person_outline, 'dosudebnoye'),
  common('Досудебное (общее)', Icons.groups_outlined, 'obshee-dosudebnoye'),
  court(
    'Заявление на судебный приказ (DOCX)',
    Icons.balance_rounded,
    'court-order',
  ),
  baosna('Экспорт БАОСНА', Icons.folder_open_outlined),
  xml('БАОСНА (XML)', Icons.code_rounded, 'baosna-xml'),
  json('БАОСНА (JSON)', Icons.data_object_rounded, 'baosna-json'),
  xls('БАОСНА (XLS)', Icons.grid_on_outlined, 'baosna-xls');

  const DocumentAction(this.label, this.icon, [this.format]);
  final String label;
  final IconData icon;
  final String? format;

  Key get key => switch (this) {
    offBalance => const Key('payment_docs_off_balance_btn'),
    _ => Key('payment_docs_${name}_btn'),
  };

  bool allowed(PermissionSnapshot permissions) => switch (this) {
    reconcile =>
      permissions.hasPermission(PermissionKey.receiptReconcileScan) ||
          permissions.hasPermission(PermissionKey.receiptReconcileRead),
    diagnostics => permissions.hasPermission(
      PermissionKey.receiptReconcileRead,
    ),
    offBalance || cashier || accountant => true,
    _ => permissions.hasReportAccess,
  };
}

typedef DocumentActionGroups = Map<String, List<DocumentAction>>;

DocumentActionGroups documentActions(
  PermissionSnapshot permissions, {
  required bool mobile,
}) => {
  'Документы': [
    for (final action in [
      DocumentAction.reconcile,
      DocumentAction.diagnostics,
      DocumentAction.offBalance,
    ])
      if (action.allowed(permissions)) action,
    if (mobile && permissions.hasReportAccess) DocumentAction.export,
  ],
  'Справка': [DocumentAction.cashier, DocumentAction.accountant],
};

const documentExports = {
  'Таблицы': [DocumentAction.excel, DocumentAction.pdf],
  'Взыскание и суд': [
    DocumentAction.personal,
    DocumentAction.common,
    DocumentAction.court,
  ],
  'Обмен данными': [DocumentAction.baosna],
};

const baosnaFormats = {
  'Формат файла': [DocumentAction.xml, DocumentAction.json, DocumentAction.xls],
};

Widget _actionRow(
  BuildContext context,
  DocumentAction action, {
  bool busy = false,
}) {
  final colors = Theme.of(context).colorScheme;
  final ink = busy ? Theme.of(context).disabledColor : colors.onSurfaceVariant;
  final isBaosna = action == DocumentAction.baosna;
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      children: [
        Icon(action.icon, color: ink, size: 21),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                busy ? 'Идёт экспорт…' : action.label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: busy ? ink : colors.onSurface,
                ),
              ),
              if (isBaosna)
                Text(
                  'XML / JSON / XLS',
                  style: TextStyle(fontSize: 13, color: ink),
                ),
            ],
          ),
        ),
        if (!busy && (isBaosna || action == DocumentAction.export))
          Icon(Icons.chevron_right_rounded, color: ink, size: 20),
      ],
    ),
  );
}

Widget _heading(BuildContext context, String label) => Semantics(
  header: true,
  child: Text(
    label,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  ),
);

List<PopupMenuEntry<DocumentAction>> documentPopup(
  BuildContext context,
  DocumentActionGroups groups,
) => [
  for (final section in groups.entries) ...[
    if (section.key != groups.keys.first) const PopupMenuDivider(),
    PopupMenuItem<DocumentAction>(
      enabled: false,
      height: 32,
      child: _heading(context, section.key),
    ),
    for (final action in section.value)
      PopupMenuItem<DocumentAction>(
        key: action.key,
        value: action,
        child: _actionRow(context, action),
      ),
  ],
];

Future<DocumentAction?> showDocumentActions(
  BuildContext context,
  String title,
  DocumentActionGroups groups, {
  bool exporting = false,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return showModalBottomSheet<DocumentAction>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    barrierColor: Colors.black54,
    backgroundColor: Theme.of(context).colorScheme.surface,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .85,
      maxWidth: 560,
    ),
    builder: (ctx) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        key: const Key('payment_docs_action_sheet'),
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 20, right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            for (final section in groups.entries) ...[
              if (section.key != groups.keys.first)
                const Divider(height: 16, indent: 20, endIndent: 20),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 2),
                child: _heading(ctx, section.key),
              ),
              for (final action in section.value)
                Semantics(
                  button: true,
                  child: InkWell(
                    key: action.key,
                    onTap: exporting && action == DocumentAction.export
                        ? null
                        : () => Navigator.pop(ctx, action),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 48),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      alignment: Alignment.centerLeft,
                      child: _actionRow(
                        ctx,
                        action,
                        busy: exporting && action == DocumentAction.export,
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    ),
  );
}
