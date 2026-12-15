import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/connectivity_provider.dart';
import '../services/whatsapp_drafts.dart';

/// Возвращает текст только после явного выбора «Проверить получателей».
class WhatsappDraftEditor extends ConsumerStatefulWidget {
  const WhatsappDraftEditor({
    super.key,
    required this.owner,
    required this.initial,
  });
  final WhatsappDrafts owner;
  final WhatsappDraft initial;
  @override
  ConsumerState<WhatsappDraftEditor> createState() =>
      _WhatsappDraftEditorState();
}

class _WhatsappDraftEditorState extends ConsumerState<WhatsappDraftEditor> {
  late final _title = TextEditingController(text: widget.initial.title);
  late final _message = TextEditingController(text: widget.initial.message);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _save({bool review = false, bool delete = false}) async {
    if (_busy || ref.read(whatsappDraftsProvider) != widget.owner) return;
    setState(() => _busy = true);
    final draft = (title: _title.text.trim(), message: _message.text.trim());
    try {
      if (delete) {
        await widget.owner.remove();
      } else {
        await widget.owner.save(draft.message, title: draft.title);
      }
      if (!mounted) return;
      if (!review) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              delete ? 'Черновик удалён' : 'Черновик сохранён на устройстве',
            ),
          ),
        );
      }
      Navigator.pop(context, review ? draft : null);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is FormatException
              ? e.message
              : 'Не удалось сохранить черновик. Проверьте доступное место на устройстве.';
        });
      }
    }
  }

  Future<void> _confirmDelete() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить черновик?'),
        content: const Text(
          'Сохранённый текст черновика будет удалён без возможности восстановления.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _save(delete: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(whatsappDraftsProvider) != widget.owner) {
      return const AlertDialog(content: Text('Доступ к черновику изменился'));
    }
    final offline = ref.watch(isOfflineProvider);
    return AlertDialog(
      title: const Text('Черновик рассылки'),
      scrollable: true,
      content: SizedBox(
        width: 450,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Сохраняются только название и текст. После подключения проверьте долги и выберите получателей заново. Автоматической отправки нет.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _title,
              key: const Key('wa_draft_title'),
              decoration: const InputDecoration(labelText: 'Название'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _message,
              key: const Key('wa_draft_text'),
              minLines: 4,
              maxLines: 9,
              decoration: const InputDecoration(
                labelText: 'Сообщение',
                alignLabelWithHint: true,
              ),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        if (widget.initial.message.isNotEmpty)
          TextButton(
            key: const Key('wa_draft_delete'),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: _busy ? null : _confirmDelete,
            child: const Text('Удалить'),
          ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton.tonal(
          key: const Key('wa_draft_save'),
          onPressed: _busy ? null : () => _save(),
          child: const Text('Сохранить'),
        ),
        if (!offline)
          FilledButton(
            key: const Key('wa_draft_review'),
            onPressed: _busy ? null : () => _save(review: true),
            child: const Text('Проверить получателей'),
          ),
      ],
    );
  }
}
