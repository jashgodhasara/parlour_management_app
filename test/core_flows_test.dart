import 'package:flutter_test/flutter_test.dart';
import 'package:parlour_management_app/core/services/billing_validation_service.dart';
import 'package:parlour_management_app/core/services/booking_slot_policy.dart';

void main() {
  group('BookingSlotPolicy', () {
    test('parses and formats 12h/24h time strings accurately', () {
      expect(BookingSlotPolicy.parseTimeToMinutes('09:00 AM'), 540);
      expect(BookingSlotPolicy.parseTimeToMinutes('12:00 PM'), 720);
      expect(BookingSlotPolicy.parseTimeToMinutes('02:30 PM'), 870);
      expect(BookingSlotPolicy.parseTimeToMinutes('14:30'), 870);
      expect(BookingSlotPolicy.parseTimeToMinutes('12:00 AM'), 0);
      expect(BookingSlotPolicy.parseTimeToMinutes('25:00'), isNull);
      expect(BookingSlotPolicy.formatMinutes(870), '02:30 PM');
    });

    test('blocks overlapping slots for a 180-minute service and allows back-to-back', () {
      final existing = [
        const ExistingBookingSlot(
          dateKey: '2026-12-27',
          startMinutes: 600, // 10:00 AM
          durationMinutes: 180, // ends 1:00 PM (780)
          status: 'Confirmed',
        ),
        const ExistingBookingSlot(
          dateKey: '2026-12-27',
          startMinutes: 840, // 2:00 PM (cancelled -> ignored)
          durationMinutes: 60,
          status: 'Cancelled',
        ),
      ];

      final candidates = [540, 600, 660, 720, 780, 840, 900]; // 9 AM .. 3 PM
      final open = BookingSlotPolicy.availableSlots(
        dateKey: '2026-12-27',
        candidateStartMinutes: candidates,
        durationMinutes: 60,
        existing: existing,
        openMinutes: 540, // 9:00 AM
        closeMinutes: 1200, // 8:00 PM
      );

      // 9:00 AM fits (9-10); 10, 11, 12 overlap; 1:00 PM, 2:00 PM, 3:00 PM are free!
      expect(open, [540, 780, 840, 900]);
    });

    test('blocks slots that run past closing time', () {
      expect(
        BookingSlotPolicy.fitsOpeningHours(
          startMinutes: 1140, // 7:00 PM
          durationMinutes: 90, // ends 8:30 PM
          openMinutes: 600, // 10:00 AM
          closeMinutes: 1200, // 8:00 PM
        ),
        isFalse,
      );
      expect(
        BookingSlotPolicy.fitsOpeningHours(
          startMinutes: 1140, // 7:00 PM
          durationMinutes: 60, // ends 8:00 PM
          openMinutes: 600,
          closeMinutes: 1200,
        ),
        isTrue,
      );
    });

    test('validates past date, advance window, and closed weekday', () {
      final today = DateTime(2026, 12, 26); // Saturday
      expect(
        BookingSlotPolicy.validateBookingDate(
          date: DateTime(2026, 12, 25),
          today: today,
        ),
        isNotNull,
      );
      expect(
        BookingSlotPolicy.validateBookingDate(
          date: DateTime(2026, 12, 28), // Monday
          today: today,
          closedWeekday: DateTime.monday,
        ),
        isNotNull,
      );
      expect(
        BookingSlotPolicy.validateBookingDate(
          date: DateTime(2027, 2, 15),
          today: today,
          maxAdvanceDays: 30,
        ),
        isNotNull,
      );
      expect(
        BookingSlotPolicy.validateBookingDate(
          date: DateTime(2026, 12, 29),
          today: today,
          maxAdvanceDays: 30,
          closedWeekday: DateTime.monday,
        ),
        isNull,
      );
    });
  });

  group('BillingValidationService', () {
    test('strictly validates currency inputs', () {
      expect(BillingValidationService.parseMoney('499').amount, 499.0);
      expect(BillingValidationService.parseMoney('1,250.50').amount, 1250.50);
      expect(BillingValidationService.parseMoney('0', allowZero: false).isValid,
          isFalse);
      expect(BillingValidationService.parseMoney('').isValid, isFalse);
      expect(BillingValidationService.parseMoney('abc').isValid, isFalse);
      expect(BillingValidationService.parseMoney('-100').isValid, isFalse);
      expect(BillingValidationService.parseMoney('12.345').isValid, isFalse);
    });

    test('computes subtotal, discount, tax, grandTotal, and balance due', () {
      final totals = BillingValidationService.calculateTotals(
        lineTotals: [500, 350.50, 149.50],
        discount: 100,
        taxPercent: 18,
        paidAmount: 500,
      );
      expect(totals.subtotal, 1000.0);
      expect(totals.discount, 100.0);
      expect(totals.taxAmount, 162.0);
      expect(totals.grandTotal, 1062.0);
      expect(totals.balanceDue, 562.0);
      expect(totals.isFullyPaid, isFalse);
    });

    test('builds valid UPI payment URI and rejects invalid UPI IDs', () {
      final uri = BillingValidationService.buildUpiPaymentUri(
        upiId: 'nupur@okaxis',
        payeeName: 'Nupur Beauty Parlour',
        amount: 850.5,
        note: 'BILL-001',
      );
      expect(uri, isNotNull);
      expect(uri!, startsWith('upi://pay?'));
      expect(uri, contains('am=850.50'));
      expect(uri, contains('cu=INR'));

      expect(
        BillingValidationService.buildUpiPaymentUri(
          upiId: 'invalid-upi',
          payeeName: 'Nupur',
          amount: 500,
        ),
        isNull,
      );
      expect(
        BillingValidationService.buildUpiPaymentUri(
          upiId: 'nupur@okaxis',
          payeeName: 'Nupur',
          amount: 0,
        ),
        isNull,
      );
    });

    test('DuplicateBillGuard blocks accidental double-taps within window', () {
      final guard = DuplicateBillGuard(window: const Duration(seconds: 60));
      final t0 = DateTime(2026, 12, 26, 10, 0, 0);

      expect(
        guard.isDuplicate(
          customerName: 'Asha',
          total: 500,
          servicesSummary: 'Facial',
          now: t0,
        ),
        isFalse,
      );

      guard.record(
        customerName: 'Asha',
        total: 500,
        servicesSummary: 'Facial',
        now: t0,
      );

      expect(
        guard.isDuplicate(
          customerName: 'asha',
          total: 500,
          servicesSummary: 'facial',
          now: t0.add(const Duration(seconds: 10)),
        ),
        isTrue,
      );

      expect(
        guard.isDuplicate(
          customerName: 'Asha',
          total: 500,
          servicesSummary: 'Facial',
          now: t0.add(const Duration(seconds: 90)),
        ),
        isFalse,
      );
    });
  });
}
