import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/server_manager.dart';
import '../utils/app_theme.dart';
import '../widgets/ios_ui.dart';

class AddServerScreen extends ConsumerStatefulWidget {
  final ServerEntry? editingServer;

  const AddServerScreen({super.key, this.editingServer});

  @override
  ConsumerState<AddServerScreen> createState() => _AddServerScreenState();
}

class _AddServerScreenState extends ConsumerState<AddServerScreen> {
  final _nameController = TextEditingController();
  final _urlController = TextEditingController();

  bool _isChecking = false;
  bool? _checkResult;
  String _checkMessage = '';

  bool get _isEditing => widget.editingServer != null;

  @override
  void initState() {
    super.initState();
    if (_isEditing) {
      _nameController.text = widget.editingServer!.name;
      _urlController.text = widget.editingServer!.displayURL;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  bool get _canSave =>
      _nameController.text.trim().isNotEmpty &&
      _urlController.text.trim().isNotEmpty;

  Future<void> _handleCheckConnection() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      setState(() {
        _checkResult = false;
        _checkMessage = 'Введите адрес сервера';
      });
      return;
    }

    FocusScope.of(context).unfocus();

    setState(() {
      _isChecking = true;
      _checkResult = null;
      _checkMessage = 'Проверка соединения...';
    });

    final (success, message) = await ServerManagerNotifier.checkConnection(url);

    if (mounted) {
      setState(() {
        _isChecking = false;
        _checkResult = success;
        _checkMessage = message;
      });
    }
  }

  Future<void> _handleSave() async {
    final name = _nameController.text.trim();
    final url = _urlController.text.trim();
    if (name.isEmpty || url.isEmpty) return;

    final notifier = ref.read(serverManagerProvider);

    if (_isEditing) {
      await notifier.updateServer(
        widget.editingServer!.id,
        name: name,
        url: url,
      );
    } else {
      final server = await notifier.addServer(name, url);
      await notifier.selectServer(server.id);
    }

    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        leading: Padding(
          padding: const EdgeInsets.all(8),
          child: IosCircleIconButton(
            icon: Icons.close_rounded,
            tooltip: 'Закрыть',
            onPressed: () => Navigator.pop(context),
          ),
        ),
        title: Text(_isEditing ? 'Редактирование' : 'Новый сервер'),
      ),
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Intro header
                  IosGlassCard(
                    padding: const EdgeInsets.all(20),
                    child: Row(
                      children: [
                        IosSquircleIcon(
                          icon: _isEditing ? Icons.edit_rounded : Icons.dns_rounded,
                          color: accent,
                          size: 48,
                          iconSize: 24,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _isEditing ? 'Редактирование сервера' : 'Подключение сервера',
                                style: TextStyle(
                                  color: colorScheme.onSurface,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Укажите название и адрес сервера теплоснабжающей организации',
                                style: TextStyle(
                                  color: colorScheme.onSurface.withAlpha(145),
                                  fontSize: 13,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),

                  const IosSectionHeader('Параметры подключения'),
                  IosGlassCard(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: _nameController,
                          style: TextStyle(color: colorScheme.onSurface, fontSize: 15.5),
                          textCapitalization: TextCapitalization.words,
                          decoration: const InputDecoration(
                            labelText: 'Название организации',
                            hintText: 'МУП Теплосеть Казань',
                            prefixIcon: Icon(Icons.business_rounded, size: 20),
                          ),
                          textInputAction: TextInputAction.next,
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _urlController,
                          style: TextStyle(color: colorScheme.onSurface, fontSize: 15.5),
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'Адрес сервера (URL)',
                            hintText: 'https://api.company.ru',
                            prefixIcon: Icon(Icons.link_rounded, size: 20),
                          ),
                          textInputAction: TextInputAction.done,
                          onChanged: (_) {
                            setState(() {
                              _checkResult = null;
                              _checkMessage = '';
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Check connection button
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton.tonalIcon(
                      onPressed: _isChecking ? null : _handleCheckConnection,
                      icon: _isChecking
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: accent,
                              ),
                            )
                          : Icon(Icons.cell_tower_rounded, size: 20, color: accent),
                      label: Text(
                        _isChecking ? 'Проверка соединения...' : 'Проверить соединение',
                        style: TextStyle(
                          color: accent,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent.withAlpha(28),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),

                  if (_checkMessage.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    IosGlassCard(
                      tintColor: _checkResult == null
                          ? null
                          : (_checkResult! ? green : red),
                      padding: const EdgeInsets.all(13),
                      child: Row(
                        children: [
                          if (_checkResult != null) ...[
                            Icon(
                              _checkResult!
                                  ? Icons.check_circle_rounded
                                  : Icons.cancel_rounded,
                              color: _checkResult! ? green : red,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: Text(
                              _checkMessage,
                              style: TextStyle(
                                color: _checkResult == null
                                    ? colorScheme.onSurface.withAlpha(155)
                                    : (_checkResult! ? green : red),
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 26),

                  // Save button
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton(
                      onPressed: _canSave ? _handleSave : null,
                      child: Text(
                        _isEditing ? 'Сохранить изменения' : 'Сохранить и подключиться',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
