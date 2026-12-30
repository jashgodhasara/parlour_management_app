class BillAuditEvent {
  const BillAuditEvent({
    required this.action, // 'created' | 'edited' | 'cancelled'
    required this.by,
    required this.at,
    this.reason = '',
  });

  final String action;
  final String by;
  final DateTime at;
  final String reason;

  Map<String, dynamic> toJson() => {
        'action': action,
        'by': by,
        'at': at.toIso8601String(),
        'reason': reason,
      };

  factory BillAuditEvent.fromJson(Map<String, dynamic> json) {
    return BillAuditEvent(
      action: (json['action'] as String?) ?? 'edited',
      by: (json['by'] as String?) ?? 'unknown',
      at: DateTime.tryParse((json['at'] as String?) ?? '') ?? DateTime.now(),
      reason: (json['reason'] as String?) ?? '',
    );
  }
}

class BillCancellationPolicy {
  static const int minReasonLength = 3;

  static String? validateReason(String rawReason) {
    final trimmed = rawReason.trim();
    if (trimmed.isEmpty) {
      return 'Cancellation reason is required.';
    }
    if (trimmed.length < minReasonLength) {
      return 'Reason must be at least $minReasonLength characters.';
    }
    return null;
  }
}
