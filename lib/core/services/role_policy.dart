import '../../auth_and_dev.dart';

/// Single source of truth for client-side role checks.
/// Mirrors server-side enforcement in `ALL/firestore.rules`.
class RolePolicy {
  static bool isAdmin(AppUserRole? role) => role == AppUserRole.owner;
  static bool isStaff(AppUserRole? role) => role == AppUserRole.staff;
  static bool isDeveloper(AppUserRole? role) => role == AppUserRole.developer;

  // Customers & appointments
  static bool canAccessCustomers(AppUserRole? role) =>
      role == AppUserRole.owner || role == AppUserRole.staff;
  static bool canDeleteCustomers(AppUserRole? role) =>
      role == AppUserRole.owner;

  static bool canAccessAppointments(AppUserRole? role) =>
      role == AppUserRole.owner || role == AppUserRole.staff;
  static bool canDeleteAppointments(AppUserRole? role) =>
      role == AppUserRole.owner;

  // Bills
  static bool canAccessBills(AppUserRole? role) =>
      role == AppUserRole.owner || role == AppUserRole.staff;
  static bool canCancelBill(AppUserRole? role) => role == AppUserRole.owner;
  static bool canHardDeleteBill(AppUserRole? role) => false;

  // Admin-only business modules (denied to Staff AND Developer)
  static bool canAccessBankBalance(AppUserRole? role) =>
      role == AppUserRole.owner;
  static bool canAccessInvestments(AppUserRole? role) =>
      role == AppUserRole.owner;
  static bool canAccessPurchases(AppUserRole? role) =>
      role == AppUserRole.owner;
  static bool canAccessReports(AppUserRole? role) =>
      role == AppUserRole.owner;
  static bool canAccessSettings(AppUserRole? role) =>
      role == AppUserRole.owner;
  static bool canManageStaff(AppUserRole? role) =>
      role == AppUserRole.owner;

  // Green API settings & sending: Admin ONLY
  static bool canReadGreenApiSettings(AppUserRole? role) =>
      role == AppUserRole.owner;
  static bool canSendWithGreenApi(AppUserRole? role) =>
      role == AppUserRole.owner;

  // Developer: license metadata ONLY (no standing customer PII access)
  static bool canManageLicenses(AppUserRole? role) =>
      role == AppUserRole.developer;
  static bool canReadCustomerPii(AppUserRole? role) =>
      role == AppUserRole.owner || role == AppUserRole.staff;
}
