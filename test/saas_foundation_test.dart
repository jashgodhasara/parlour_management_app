import 'package:flutter_test/flutter_test.dart';
import 'package:parlour_management_app/app/l10n.dart';
import 'package:parlour_management_app/app/route_guard.dart';
import 'package:parlour_management_app/core/license/license_policy.dart';

void main() {
  group('RouteGuard (path + hash routing & strict isolation)', () {
    test('parses path and hash routes accurately', () {
      expect(RouteGuard.parse(path: '/admin', fragment: '').entrance,
          AppEntrance.adminLogin);
      expect(RouteGuard.parse(path: '/', fragment: '/admin').entrance,
          AppEntrance.adminLogin);
      expect(RouteGuard.parse(path: '/staff/', fragment: '').entrance,
          AppEntrance.staffLogin);
      expect(RouteGuard.parse(path: '/', fragment: '#/staff').entrance,
          AppEntrance.staffLogin);
      expect(RouteGuard.parse(path: '/license', fragment: '').entrance,
          AppEntrance.licensePortal);
      expect(RouteGuard.parse(path: '/', fragment: '/license').entrance,
          AppEntrance.licensePortal);

      final book = RouteGuard.parse(path: '/book/nupur', fragment: '');
      expect(book.entrance, AppEntrance.publicBooking);
      expect(book.parlourId, 'nupur');

      final bookHash = RouteGuard.parse(path: '/', fragment: '/book/anand');
      expect(bookHash.entrance, AppEntrance.publicBooking);
      expect(bookHash.parlourId, 'anand');

      expect(RouteGuard.parse(path: '/', fragment: '').entrance,
          AppEntrance.clientPortal);
    });

    test('never drops a user into the wrong role panel', () {
      expect(
        RouteGuard.canAccessEntrance(
          role: TenantRole.developer,
          entrance: AppEntrance.licensePortal,
        ),
        isTrue,
      );
      expect(
        RouteGuard.canAccessEntrance(
          role: TenantRole.developer,
          entrance: AppEntrance.adminLogin,
        ),
        isFalse,
      );
      expect(
        RouteGuard.canAccessEntrance(
          role: TenantRole.admin,
          entrance: AppEntrance.licensePortal,
        ),
        isFalse,
      );
      expect(
        RouteGuard.canAccessEntrance(
          role: TenantRole.staff,
          entrance: AppEntrance.adminLogin,
        ),
        isFalse,
      );
      expect(
        RouteGuard.canAccessEntrance(
          role: TenantRole.staff,
          entrance: AppEntrance.clientPortal,
        ),
        isTrue,
      );
      expect(
        RouteGuard.canAccessEntrance(
          role: TenantRole.none,
          entrance: AppEntrance.publicBooking,
        ),
        isTrue,
      );
    });
  });

  group('LicensePolicy', () {
    test('creates 10-day demo trial and converts to 1-year paid plan', () {
      final start = DateTime(2026, 12, 26);
      final trial = LicensePolicy.createTrial(parlourId: 'nupur', now: start);
      expect(trial.plan, 'demo');
      expect(trial.daysLeft(now: start), 10);
      expect(trial.canCreateBills(now: start), isTrue);
      expect(trial.canExportOwnData(), isTrue);

      final paid = LicensePolicy.convertToPaid(current: trial, now: start);
      expect(paid.plan, 'paid');
      expect(paid.status, LicenseStatus.paid);
      expect(paid.daysLeft(now: start), 365);
      expect(paid.canCreateBills(now: start), isTrue);
    });

    test('expired and blocked parlours cannot create bills but can export data', () {
      final past = DateTime(2026, 12, 1);
      final now = DateTime(2026, 12, 26);

      final expired = LicenseInfo(
        parlourId: 'p1',
        plan: 'demo',
        status: LicenseStatus.trial,
        validFrom: past.subtract(const Duration(days: 10)),
        validTo: past,
      );
      expect(expired.isExpired(now: now), isTrue);
      expect(expired.canCreateBills(now: now), isFalse);
      expect(expired.canExportOwnData(), isTrue);

      final blocked = LicenseInfo(
        parlourId: 'p1',
        plan: 'paid',
        status: LicenseStatus.blocked,
        validFrom: now,
        validTo: now.add(const Duration(days: 300)),
      );
      expect(blocked.isBlocked(), isTrue);
      expect(blocked.canCreateBills(now: now), isFalse);
      expect(blocked.canExportOwnData(), isTrue);
    });

    test('soft delete keeps 30-day restore window', () {
      final deletedAt = DateTime(2026, 12, 1);
      final info = LicenseInfo(
        parlourId: 'p1',
        plan: 'paid',
        status: LicenseStatus.deleted,
        validFrom: DateTime(2026, 1, 1),
        validTo: DateTime(2027, 1, 1),
        deletedAt: deletedAt,
      );
      expect(info.canCreateBills(now: deletedAt), isFalse);
      expect(info.canRestore(now: deletedAt.add(const Duration(days: 29))), isTrue);
      expect(info.canRestore(now: deletedAt.add(const Duration(days: 31))), isFalse);
    });
  });

  group('AppStrings EN + Gujarati', () {
    test('returns localized strings for English and Gujarati', () {
      final en = AppStrings(AppLanguage.en);
      final gu = AppStrings(AppLanguage.gu);
      expect(en.navBilling, 'Billing');
      expect(gu.navBilling, 'બિલિંગ');
      expect(en.cancelBill, 'Cancel Bill');
      expect(gu.cancelBill, 'બિલ રદ કરો');
    });
  });
}
