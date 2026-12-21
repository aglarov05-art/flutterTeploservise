import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resident_dossier_models.dart';
import '../services/resident_dossier_service.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import 'resident_dossier_screen.dart';

/// Очередь проверки анкет и документов жильцов.
class DossierReviewQueueScreen extends ConsumerStatefulWidget {
  const DossierReviewQueueScreen({super.key});

  @override
  ConsumerState<DossierReviewQueueScreen> createState() =>
      _DossierReviewQueueScreenState();
}

class _DossierReviewQueueScreenState
    extends ConsumerState<DossierReviewQueueScreen>
    with RealtimeScreenMixin<DossierReviewQueueScreen> {
  String _status = 'pending';
  final _searchCtrl = TextEditingController();
  DossierQueuePage? _page;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'resident_profile', 'resident_document', 'resident', 'account'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Timer? _debounce;
  int _liveRequest = 0;

  Future<void> _load({bool silent = false}) async {
    _debounce?.cancel();
    final load = ++_liveRequest;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final page = await ref.read(residentDossierServiceProvider).getQueue(
            status: _status,
            search: _searchCtrl.text,
          );
      if (!mounted || load != _liveRequest) return;
      setState(() {
        _page = page;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || load != _liveRequest) return;
      if (!silent || _page == null) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final page = _page;

    return Scaffold(
      appBar: AppBar(
        title: Text(MediaQuery.sizeOf(context).width < 460
            ? 'Досье жильцов'
            : 'Досье и документы жильцов'),
        actions: [
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _load,
          ),
          const SizedBox(width: 10),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          maxWidth: 880,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Column(
                  children: [
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (_) {
                        ++_liveRequest;
                        _debounce?.cancel();
                        setState(() {});
                        _debounce = Timer(const Duration(milliseconds: 300), () {
                          if (mounted) _load();
                        });
                      },
                      onSubmitted: (_) => _load(),
                      decoration: InputDecoration(
                        hintText: 'Поиск по ЛС, ФИО или адресу',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  _load();
                                },
                              )
                            : null,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        _filterChip('pending', 'На проверке${page != null ? ' (${page.totalPendingAccounts})' : ''}'),
                        _filterChip('needs_correction', 'На доработке'),
                        _filterChip('verified', 'Подтверждённые'),
                        _filterChip('all', 'Все с досье'),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? IosEmptyState(
                            icon: Icons.error_outline_rounded,
                            iconColor: AppTheme.red(context),
                            title: 'Ошибка загрузки очереди',
                            subtitle: _error!,
                            action: FilledButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Повторить'),
                            ),
                          )
                        : (page == null || page.items.isEmpty)
                            ? const IosEmptyState(
                                icon: Icons.verified_user_outlined,
                                title: 'Очередь пуста',
                                subtitle:
                                    'В выбранной категории пока нет анкет или документов жильцов.',
                              )
                            : RefreshIndicator(
                                onRefresh: _load,
                                child: ListView.separated(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 4, 16, 32),
                                  itemCount: page.items.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 10),
                                  itemBuilder: (_, idx) {
                                    final item = page.items[idx];
                                    return IosGlassCard(
                                      child: ListTile(
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 6,
                                        ),
                                        leading: IosSquircleIcon(
                                          icon: Icons.badge_rounded,
                                          color: dossierReviewStatusColor(
                                              item.reviewStatus),
                                          size: 40,
                                        ),
                                        title: Text(
                                          '${item.fio ?? 'Без ФИО'} · ЛС ${item.accountNumber}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        subtitle: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            if (item.address != null)
                                              Text(
                                                item.address!,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: cs.onSurface
                                                      .withAlpha(150),
                                                ),
                                              ),
                                            const SizedBox(height: 6),
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 4,
                                              children: [
                                                IosStatusPill(
                                                  label:
                                                      dossierReviewStatusLabel(
                                                          item.reviewStatus),
                                                  color:
                                                      dossierReviewStatusColor(
                                                          item.reviewStatus),
                                                ),
                                                IosStatusPill(
                                                  label:
                                                      'Полнота ${item.completenessPercent}%',
                                                  color: item.completenessPercent >=
                                                          80
                                                      ? AppTheme.green(context)
                                                      : AppTheme.orange(context),
                                                ),
                                                if (item.pendingDocsCount > 0)
                                                  IosStatusPill(
                                                    label:
                                                        'Новых док.: ${item.pendingDocsCount}',
                                                    color:
                                                        AppTheme.red(context),
                                                  )
                                                else if (item.docsCount > 0)
                                                  IosStatusPill(
                                                    label:
                                                        'Док.: ${item.docsCount}',
                                                    color: AppTheme.accent(
                                                        context),
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ),
                                        trailing: const Icon(
                                            Icons.chevron_right_rounded),
                                        onTap: () async {
                                          await Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  ResidentDossierScreen(
                                                accountId: item.accountId,
                                                accountTitle:
                                                    'ЛС ${item.accountNumber}',
                                              ),
                                            ),
                                          );
                                          if (mounted) _load();
                                        },
                                      ),
                                    );
                                  },
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterChip(String code, String label) {
    final selected = _status == code;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) {
        if (_status == code) return;
        setState(() => _status = code);
        _load();
      },
    );
  }
}
