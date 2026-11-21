import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/payment_documents_screen.dart';

void main() {
  group('buildPaymentDocumentsQueryParams', () {
    test('без поиска передаёт выбранную сортировку', () {
      final params = buildPaymentDocumentsQueryParams(
        sortBy: 'address',
        sortOrder: 'asc',
      );
      expect(params['sort_by'], 'address');
      expect(params['sort_order'], 'asc');
      expect(params.containsKey('search'), isFalse);
    });

    test('поиск по номеру дома («150а») сохраняет сортировку по адресу от малого к большому', () {
      final params = buildPaymentDocumentsQueryParams(
        search: ' 150а ',
        sortBy: 'address',
        sortOrder: 'asc',
      );
      expect(params['search'], '150а');
      expect(params['sort_by'], 'address');
      expect(params['sort_order'], 'asc');
    });

    test('поиск по ФИО или дому уважает выбранную пользователем сортировку', () {
      final params = buildPaymentDocumentsQueryParams(
        search: '150а',
        sortBy: 'debt_end',
        sortOrder: 'desc',
      );
      expect(params['search'], '150а');
      expect(params['sort_by'], 'debt_end');
      expect(params['sort_order'], 'desc');
    });

    test('поиск «дом,кв» (включая литеры и точку) включает сортировку по квартире', () {
      for (final query in ['25,10', '25.10', '150а,10', '150А, 4А', '25 , 5']) {
        final params = buildPaymentDocumentsQueryParams(
          search: query,
          sortBy: 'debt_end',
          sortOrder: 'desc',
        );
        expect(params['search'], query);
        expect(params['sort_by'], 'apartment', reason: 'query=$query');
        expect(params['sort_order'], 'asc', reason: 'query=$query');
      }
    });

    test('фильтры передаются только когда заданы', () {
      final params = buildPaymentDocumentsQueryParams(
        accountId: 7,
        periodDate: '2026-10-01',
        locationId: 40207,
        sortBy: 'address',
        sortOrder: 'asc',
        hasDebt: true,
        minDebt: 100,
        maxDebt: 5000,
      );
      expect(params['account_id'], 7);
      expect(params['period_date'], '2026-10-01');
      expect(params['location_id'], 40207);
      expect(params['has_debt'], isTrue);
      expect(params.containsKey('has_overpayment'), isFalse);
      expect(params['min_debt'], 100);
      expect(params['max_debt'], 5000);
    });
  });
}
