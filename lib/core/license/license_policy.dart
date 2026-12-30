enum LicenseStatus { trial, paid, expired, blocked, deleted }

class LicenseInfo {
  const LicenseInfo({
    required this.parlourId,
    required this.plan, // 'demo' | 'paid'
    required this.status,
    required this.validFrom,
    required this.validTo,
    this.deletedAt,
  });

  final String parlourId;
  final String plan;
  final LicenseStatus status;
  final DateTime validFrom;
  final DateTime validTo;
  final DateTime? deletedAt;

  int daysLeft({DateTime? now}) {
    final base = now ?? DateTime.now();
    final today = DateTime(base.year, base.month, base.day);
    final end = DateTime(validTo.year, validTo.month, validTo.day);
    return end.difference(today).inDays;
  }

  bool isExpired({DateTime? now}) {
    if (status == LicenseStatus.expired) return true;
    return daysLeft(now: now) < 0;
  }

  bool isBlocked() => status == LicenseStatus.blocked;

  bool isDeleted() => status == LicenseStatus.deleted;

  /// Soft-deleted parlours stay restorable for 30 days.
  bool canRestore({DateTime? now}) {
    if (status != LicenseStatus.deleted || deletedAt == null) return false;
    final base = now ?? DateTime.now();
    return base.difference(deletedAt!).inDays <= 30;
  }

  /// Active parlours can create bills; expired/blocked/deleted cannot.
  bool canCreateBills({DateTime? now}) {
    if (isBlocked() || isDeleted()) return false;
    return !isExpired(now: now);
  }

  /// Even expired or blocked parlours can ALWAYS export their own data.
  bool canExportOwnData() => !isDeleted();
}

/// Pure Dart defaults matching the Parlour Pro SaaS product spec.
class LicensePolicy {
  LicensePolicy._();

  static const int defaultTrialDays = 10;
  static const int paidValidityDays = 365;
  static const int softDeleteRestoreDays = 30;

  static LicenseInfo createTrial({
    required String parlourId,
    DateTime? now,
    int days = defaultTrialDays,
  }) {
    final base = now ?? DateTime.now();
    final start = DateTime(base.year, base.month, base.day);
    return LicenseInfo(
      parlourId: parlourId,
      plan: 'demo',
      status: LicenseStatus.trial,
      validFrom: start,
      validTo: start.add(Duration(days: days)),
    );
  }

  static LicenseInfo convertToPaid({
    required LicenseInfo current,
    DateTime? now,
    int days = paidValidityDays,
  }) {
    final base = now ?? DateTime.now();
    final start = DateTime(base.year, base.month, base.day);
    return LicenseInfo(
      parlourId: current.parlourId,
      plan: 'paid',
      status: LicenseStatus.paid,
      validFrom: start,
      validTo: start.add(Duration(days: days)),
    );
  }
}
