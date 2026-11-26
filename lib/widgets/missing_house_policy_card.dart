import 'package:flutter/material.dart';

import '../models/import_policy_models.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Вариант котельной для выпадающих списков Центра импорта.
class BoilerHouseOption {
  final int id;
  final String name;

  const BoilerHouseOption({required this.id, required this.name});
}

/// Карточка явной политики зависимостей МКД ↔ ЛС / XLS.
///
/// По умолчанию `createMissingHouses == false` (строгий порядок: сначала МКД на
/// Шаге 1, затем ЛС и XLS). При включении автосоздания обязательно требует выбор
/// котельной по умолчанию (с возможностью переопределить котельную per-house
/// после Dry-Run).
class MissingHousePolicyCard extends StatelessWidget {
  final MissingEntityPolicy missing;
  final List<BoilerHouseOption> boilerHouses;
  final int? defaultBoilerHouseId;
  final ValueChanged<MissingEntityPolicy> onMissingChanged;
  final ValueChanged<int?> onDefaultBoilerHouseChanged;
  final bool showCreateHousesToggle;
  final bool showCreateAccountsToggle;
  final String createAccountsTitle;
  final String createAccountsSubtitle;
  final bool enabled;

  const MissingHousePolicyCard({
    super.key,
    required this.missing,
    required this.boilerHouses,
    required this.defaultBoilerHouseId,
    required this.onMissingChanged,
    required this.onDefaultBoilerHouseChanged,
    this.showCreateHousesToggle = true,
    this.showCreateAccountsToggle = false,
    this.createAccountsTitle = 'Создавать отсутствующие лицевые счета',
    this.createAccountsSubtitle =
        'Если выключено — обновляются только уже существующие в базе счета',
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final needsBoiler = missing.createMissingHouses &&
        missing.requireBoilerHouseForNewHouse &&
        defaultBoilerHouseId == null &&
        missing.houseBoilerMap.isEmpty;

    return IosGlassCard(
      tintColor: missing.createMissingHouses ? orange : null,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.apartment_rounded,
                color: missing.createMissingHouses ? orange : accent,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Зависимость МКД и новых записей',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      missing.createMissingHouses
                          ? 'Автосоздание отсутствующих домов включено'
                          : 'Строгий порядок: отсутствующие дома не создаются',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (showCreateHousesToggle) ...[
            const SizedBox(height: 6),
            SwitchListTile.adaptive(
              key: const ValueKey('missing_houses_create_switch'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: missing.createMissingHouses,
              onChanged: enabled
                  ? (v) => onMissingChanged(
                        missing.copyWith(
                          createMissingHouses: v,
                          requireBoilerHouseForNewHouse: true,
                        ),
                      )
                  : null,
              title: const Text(
                'Создавать отсутствующие дома (МКД)',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                missing.createMissingHouses
                    ? 'Новые дома будут созданы с привязкой к выбранной котельной. '
                        'После проверки (Dry-Run) можно назначить котельную каждому дому отдельно.'
                    : 'Рекомендуется: неизвестные адреса пропускаются и показываются в предпросмотре, '
                        'чтобы сначала загрузить справочник МКД на Шаге 1.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurface.withAlpha(150),
                ),
              ),
            ),
            if (missing.createMissingHouses) ...[
              const SizedBox(height: 6),
              DropdownButtonFormField<int?>(
                key: const ValueKey('missing_houses_boiler_dropdown'),
                initialValue: boilerHouses.any((b) => b.id == defaultBoilerHouseId)
                    ? defaultBoilerHouseId
                    : null,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'Котельная по умолчанию для новых домов *',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('— Не выбрана —'),
                  ),
                  for (final bh in boilerHouses)
                    DropdownMenuItem<int?>(
                      value: bh.id,
                      child: Text(
                        bh.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: enabled ? onDefaultBoilerHouseChanged : null,
              ),
              if (needsBoiler) ...[
                const SizedBox(height: 6),
                Row(
                  key: const ValueKey('missing_houses_boiler_warning'),
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 16, color: orange),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Выберите котельную — иначе сервер отклонит автосоздание новых домов.',
                        style: TextStyle(fontSize: 11.5, color: orange),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ],
          if (showCreateAccountsToggle) ...[
            if (showCreateHousesToggle) const Divider(height: 16),
            SwitchListTile.adaptive(
              key: const ValueKey('missing_accounts_create_switch'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: missing.createMissingAccounts,
              onChanged: enabled
                  ? (v) => onMissingChanged(
                        missing.copyWith(createMissingAccounts: v),
                      )
                  : null,
              title: Text(
                createAccountsTitle,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                createAccountsSubtitle,
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurface.withAlpha(150),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
