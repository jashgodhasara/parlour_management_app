import 'package:flutter_test/flutter_test.dart';
import 'package:parlour_management_app/core/services/firestore_repository.dart';

void main() {
  group('MigrationPlan (Legacy JSON -> separate Firestore documents)', () {
    test('splits collections into separate document maps with safe IDs', () {
      final legacy = {
        'customers': [
          {'id': 'c 1', 'name': 'Client A'},
          {'name': 'Client B'},
        ],
        'appointments': [
          {'id': 'APPT/001', 'customerName': 'Client A', 'timeSlot': '10:30 AM'},
        ],
        'bills': [
          {'id': 'BILL/001', 'customerName': 'Client A', 'total': 500},
        ],
        'services': [
          {'name': 'Threading', 'price': 50},
        ],
        'purchases': [
          {'invoiceId': 'PI-001', 'itemName': 'Cream', 'unitPrice': 200},
        ],
        'investments': [
          {'id': 'INV-1', 'title': 'Self', 'amount': 1000},
        ],
        'bankAccounts': [
          {'id': 'BANK-1', 'name': 'Main Bank', 'balance': 5000},
        ],
        'settings': {
          'parlourName': 'Test Studio',
          'greenApiUrl': 'https://api.green-api.com',
          'greenApiInstanceId': 'instance-placeholder',
          'greenApiToken': 'token-placeholder',
          'ownerPin': 'legacy-should-strip',
          'staffPin': 'legacy-should-strip',
        },
      };

      final plan = MigrationPlan.fromLegacyPayload(legacy);

      expect(plan.totalRecords, 8);
      expect(plan.customers.containsKey('c_1'), isTrue);
      expect(plan.customers.containsKey('Client_B'), isTrue);
      expect(plan.appointments.containsKey('APPT_001'), isTrue);
      expect(plan.bills.containsKey('BILL_001'), isTrue);
      expect(plan.services.containsKey('Threading'), isTrue);
      expect(plan.purchases.containsKey('PI-001'), isTrue);
      expect(plan.investments.containsKey('INV-1'), isTrue);
      expect(plan.bankAccounts.containsKey('BANK-1'), isTrue);

      // Green API credentials isolated into admin-only settings/greenApi doc
      expect(plan.generalSettings.containsKey('greenApiToken'), isFalse);
      expect(plan.generalSettings.containsKey('greenApiInstanceId'), isFalse);
      expect(plan.greenApiSettings['greenApiToken'], 'token-placeholder');

      // Legacy PINs stripped during migration
      expect(plan.generalSettings.containsKey('ownerPin'), isFalse);
      expect(plan.generalSettings.containsKey('staffPin'), isFalse);
      expect(plan.generalSettings['parlourName'], 'Test Studio');
    });

    test('handles empty legacy payload safely without throwing', () {
      final plan = MigrationPlan.fromLegacyPayload({});
      expect(plan.totalRecords, 0);
      expect(plan.customers, isEmpty);
      expect(plan.bills, isEmpty);
      expect(plan.generalSettings, isEmpty);
    });
  });
}
