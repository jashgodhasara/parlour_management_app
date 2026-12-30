import 'package:flutter_test/flutter_test.dart';
import 'package:parlour_management_app/core/models/bill_audit.dart';

void main() {
  group('BillCancellationPolicy & BillAuditEvent', () {
    test('rejects empty or too-short cancellation reasons', () {
      expect(BillCancellationPolicy.validateReason(''), isNotNull);
      expect(BillCancellationPolicy.validateReason('  '), isNotNull);
      expect(BillCancellationPolicy.validateReason('no'), isNotNull);
    });

    test('accepts valid cancellation reasons', () {
      expect(BillCancellationPolicy.validateReason('Duplicate bill'), isNull);
      expect(BillCancellationPolicy.validateReason('Wrong amount'), isNull);
    });

    test('BillAuditEvent serializes and deserializes cleanly', () {
      final now = DateTime.parse('2026-12-14T12:00:00.000Z');
      final event = BillAuditEvent(
        action: 'cancelled',
        by: 'admin',
        at: now,
        reason: 'Customer requested cancellation',
      );

      final roundTrip = BillAuditEvent.fromJson(event.toJson());
      expect(roundTrip.action, 'cancelled');
      expect(roundTrip.by, 'admin');
      expect(roundTrip.at.toUtc(), now);
      expect(roundTrip.reason, 'Customer requested cancellation');
    });
  });
}
