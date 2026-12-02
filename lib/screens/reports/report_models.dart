import 'package:flutter/material.dart';

/// Определение секции отчёта — метаданные для конфигуратора.
class SectionDef {
  final String key;
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;

  const SectionDef(this.key, this.icon, this.color, this.title, this.subtitle);
}

/// Все секции отчёта.
final sectionDefinitions = <SectionDef>[
  SectionDef(
    'summary',
    Icons.pie_chart,
    Colors.blue,
    'Общая сводка',
    'Баланс долга, текущая собираемость, охват ЛС и хроники',
  ),
  SectionDef(
    'top_houses',
    Icons.apartment,
    Colors.orange,
    'Топ домов по долгу',
    'Валовой долг, текущая собираемость, охват и хроники по домам',
  ),
  SectionDef(
    'top_debtors',
    Icons.person_off,
    Colors.red,
    'Топ должников',
    'Давность, долг с, риск СИД >36 мес. и готовность к суд. приказу',
  ),
  SectionDef(
    'last_payments',
    Icons.payment,
    Colors.green,
    'Крупнейшие оплаты',
    'Крупнейшие платежи периода с расшифровкой (текущее / долг / аванс)',
  ),
  SectionDef(
    'monthly_dynamics',
    Icons.show_chart,
    Colors.cyan,
    'Динамика по периодам',
    'Текущая собираемость, охват ЛС, структура оплат и движение долга',
  ),
  SectionDef(
    'by_services',
    Icons.category,
    Colors.amber,
    'Разбивка по услугам',
    'Начисления, оплаты, текущая собираемость и сальдо по услугам',
  ),
  SectionDef(
    'overpayments',
    Icons.trending_down,
    Colors.teal,
    'Переплаты',
    'Абоненты с авансом / отрицательным сальдо',
  ),
  SectionDef(
    'best_payers',
    Icons.star,
    Colors.purple,
    'Лучшие плательщики',
    'Стабильные плательщики без долга за всю историю',
  ),
  SectionDef(
    'payment_trend',
    Icons.trending_up,
    Colors.indigo,
    'Тренд собираемости и долга',
    'Изменение текущей собираемости, охвата ЛС и портфеля долга',
  ),
  SectionDef(
    'recalc_analysis',
    Icons.sync_alt,
    Colors.deepOrange,
    'Анализ перерасчётов',
    'Перерасчёты по услугам и аномалии (>10%)',
  ),
  SectionDef(
    'debt_aging',
    Icons.hourglass_bottom,
    Colors.brown,
    'Старение долгов и дисциплина',
    'Давность неоплаты (1–2, 3–5, 6–11, 12+ мес., никогда) и Парето',
  ),
  SectionDef(
    'location_comparison',
    Icons.compare_arrows,
    Colors.blueGrey,
    'Сравнение домов',
    'ЛС, текущая собираемость, охват, ср. долг и доля хроников',
  ),

  // ── Касса и платежи ──
  SectionDef(
    'cashier_shift',
    Icons.point_of_sale,
    Colors.green,
    'Кассовая смена',
    'Принято за день: по услугам и кассирам',
  ),
  SectionDef(
    'payments_register',
    Icons.receipt_long,
    Colors.teal,
    'Реестр платежей',
    'Построчно: канал (Касса / XLS), ЛС, плательщик, сумма, источник',
  ),
  SectionDef(
    'cashier_performance',
    Icons.badge,
    Colors.indigo,
    'Работа кассиров',
    'Принято, средний платёж, отмены по каждому',
  ),
  SectionDef(
    'payment_structure',
    Icons.call_split,
    Colors.deepPurple,
    'Структура поступлений',
    'Разбивка оплат (Касса и/или XLS): текущее, погашение долга, аванс',
  ),

  // ── Честные итоги по всей базе ──
  SectionDef(
    'collection_summary',
    Icons.account_balance_wallet,
    Colors.blue,
    'Собираемость (детально)',
    'Текущая (0–100%), охват ЛС, приток/начисл., структура оплат',
  ),
  SectionDef(
    'debt_distribution',
    Icons.bar_chart,
    Colors.red,
    'Распределение долгов по суммам',
    'Группы долга в рублях по всей базе',
  ),
];

/// Группы секций для конфигуратора.
const sectionGroups = <String, List<String>>{
  '📊 Обзор': ['summary', 'collection_summary', 'monthly_dynamics', 'payment_trend'],
  '💰 Касса и платежи': [
    'cashier_shift', 'payments_register', 'cashier_performance', 'payment_structure',
  ],
  '📋 Детализация': ['top_houses', 'top_debtors', 'best_payers', 'last_payments', 'location_comparison'],
  '🔍 Долги и услуги': ['debt_aging', 'debt_distribution', 'by_services', 'recalc_analysis', 'overpayments'],
};

/// Пресеты по роли: что человеку реально нужно показать руководству.
const reportPresets = <String, Map<String, List<String>>>{
  '💰 Кассиру': {'keys': [
    'cashier_shift', 'payments_register', 'payment_structure',
  ]},
  '📒 Бухгалтеру': {'keys': [
    'collection_summary', 'by_services', 'recalc_analysis',
    'payments_register', 'overpayments',
  ]},
  '📊 Директору': {'keys': [
    'collection_summary', 'monthly_dynamics', 'payment_trend',
    'debt_aging', 'debt_distribution', 'location_comparison', 'cashier_performance',
  ]},
  '⚖️ Юристу': {'keys': [
    'debt_aging', 'top_debtors', 'debt_distribution', 'overpayments',
  ]},
  '🔍 Контроль кассы': {'keys': [
    'cashier_performance', 'payment_structure', 'recalc_analysis', 'overpayments',
  ]},
};

/// Секции-потомки — не делают сетевых запросов, вычисляются из данных других секций.
/// `debt_aging` теперь серверная (по всей базе), а не производная от топ-N!
const derivedSections = {'payment_trend', 'recalc_analysis', 'location_comparison'};

/// Дефолтные значения секций (без дублирования summary + collection_summary).
Map<String, bool> defaultSections() => {
  'summary': false,
  'top_houses': false,
  'top_debtors': true,
  'last_payments': false,
  'monthly_dynamics': false,
  'by_services': false,
  'overpayments': false,
  'best_payers': false,
  'payment_trend': false,
  'recalc_analysis': false,
  'debt_aging': true,
  'location_comparison': false,
  'cashier_shift': false,
  'payments_register': false,
  'cashier_performance': false,
  'payment_structure': false,
  'collection_summary': true,
  'debt_distribution': false,
};
