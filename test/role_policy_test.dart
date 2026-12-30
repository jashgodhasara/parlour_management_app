import 'package:flutter_test/flutter_test.dart';
import 'package:parlour_management_app/auth_and_dev.dart';
import 'package:parlour_management_app/core/services/role_policy.dart';

void main() {
  group('RolePolicy', () {
    test('Admin (owner) has full parlour access except hard bill delete', () {
      const r = AppUserRole.owner;
      expect(RolePolicy.canAccessCustomers(r), isTrue);
      expect(RolePolicy.canDeleteCustomers(r), isTrue);
      expect(RolePolicy.canAccessBills(r), isTrue);
      expect(RolePolicy.canCancelBill(r), isTrue);
      expect(RolePolicy.canHardDeleteBill(r), isFalse);
      expect(RolePolicy.canAccessBankBalance(r), isTrue);
      expect(RolePolicy.canAccessInvestments(r), isTrue);
      expect(RolePolicy.canAccessPurchases(r), isTrue);
      expect(RolePolicy.canAccessReports(r), isTrue);
      expect(RolePolicy.canAccessSettings(r), isTrue);
      expect(RolePolicy.canManageStaff(r), isTrue);
      expect(RolePolicy.canReadGreenApiSettings(r), isTrue);
      expect(RolePolicy.canSendWithGreenApi(r), isTrue);
      expect(RolePolicy.canReadCustomerPii(r), isTrue);
    });

    test('Staff has customers, appointments, billing only — no deletes or admin modules', () {
      const r = AppUserRole.staff;
      expect(RolePolicy.canAccessCustomers(r), isTrue);
      expect(RolePolicy.canDeleteCustomers(r), isFalse);
      expect(RolePolicy.canAccessAppointments(r), isTrue);
      expect(RolePolicy.canDeleteAppointments(r), isFalse);
      expect(RolePolicy.canAccessBills(r), isTrue);
      expect(RolePolicy.canCancelBill(r), isFalse);
      expect(RolePolicy.canHardDeleteBill(r), isFalse);
      expect(RolePolicy.canAccessBankBalance(r), isFalse);
      expect(RolePolicy.canAccessInvestments(r), isFalse);
      expect(RolePolicy.canAccessPurchases(r), isFalse);
      expect(RolePolicy.canAccessReports(r), isFalse);
      expect(RolePolicy.canAccessSettings(r), isFalse);
      expect(RolePolicy.canManageStaff(r), isFalse);
      expect(RolePolicy.canReadGreenApiSettings(r), isFalse);
      expect(RolePolicy.canSendWithGreenApi(r), isFalse);
    });

    test('Developer has NO standing access to customer PII or Green API', () {
      const r = AppUserRole.developer;
      expect(RolePolicy.canManageLicenses(r), isTrue);
      expect(RolePolicy.canReadCustomerPii(r), isFalse);
      expect(RolePolicy.canAccessCustomers(r), isFalse);
      expect(RolePolicy.canAccessBills(r), isFalse);
      expect(RolePolicy.canAccessBankBalance(r), isFalse);
      expect(RolePolicy.canAccessInvestments(r), isFalse);
      expect(RolePolicy.canAccessPurchases(r), isFalse);
      expect(RolePolicy.canAccessReports(r), isFalse);
      expect(RolePolicy.canAccessSettings(r), isFalse);
      expect(RolePolicy.canReadGreenApiSettings(r), isFalse);
      expect(RolePolicy.canSendWithGreenApi(r), isFalse);
    });
  });
}
