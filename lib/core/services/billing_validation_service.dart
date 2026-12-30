class MoneyParseResult {
  const MoneyParseResult({
    required this.isValid,
    this.amount,
    this.error,
  });

  final bool isValid;
  final double? amount;
  final String? error;
}

class BillTotals {
  const BillTotals({
    required this.subtotal,
    required this.discount,
    required this.taxAmount,
    required this.grandTotal,
    required this.paidAmount,
    required this.balanceDue,
  });

  final double subtotal;
  final double discount;
  final double taxAmount;
  final double grandTotal;
  final double paidAmount;
  final double balanceDue;

  bool get isFullyPaid => balanceDue <= 0.009;
}

/// Strict money validation, billing math, UPI QR link builder, and
/// duplicate-submission protection for daily parlour billing.
class BillingValidationService {
  BillingValidationService._();

  static final RegExp _upiRegex = RegExp(r'^[a-zA-Z0-9._-]{2,256}@[a-zA-Z]{2,64}$');

  static double _round2(double value) => (value * 100).roundToDouble() / 100;

  /// Strictly parses a currency input string. Rejects blank, non-numeric,
  /// negative, or >2-decimal values instead of silently converting to `0`.
  static MoneyParseResult parseMoney(
    String raw, {
    bool allowZero = true,
    String fieldLabel = 'Amount',
  }) {
    final cleaned = raw.trim().replaceAll(',', '').replaceAll('₹', '');
    if (cleaned.isEmpty) {
      return MoneyParseResult(
        isValid: false,
        error: '$fieldLabel is required.',
      );
    }
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(cleaned)) {
      if (cleaned.startsWith('-')) {
        return MoneyParseResult(
          isValid: false,
          error: '$fieldLabel cannot be negative.',
        );
      }
      return MoneyParseResult(
        isValid: false,
        error: 'Enter a valid number for $fieldLabel (max 2 decimals).',
      );
    }
    final parsed = double.tryParse(cleaned);
    if (parsed == null || !parsed.isFinite) {
      return MoneyParseResult(
        isValid: false,
        error: 'Enter a valid number for $fieldLabel.',
      );
    }
    if (!allowZero && parsed <= 0) {
      return MoneyParseResult(
        isValid: false,
        error: '$fieldLabel must be greater than 0.',
      );
    }
    return MoneyParseResult(isValid: true, amount: _round2(parsed));
  }

  /// Calculates rounded bill totals cleanly with clamped discount and tax.
  static BillTotals calculateTotals({
    required List<double> lineTotals,
    double discount = 0,
    double taxPercent = 0,
    double paidAmount = 0,
  }) {
    final subtotal = _round2(
      lineTotals.fold<double>(0, (sum, item) => sum + (item > 0 ? item : 0)),
    );
    final safeDiscount = _round2(discount.clamp(0, subtotal));
    final taxable = _round2(subtotal - safeDiscount);
    final safeTaxPercent = taxPercent.clamp(0, 100);
    final taxAmount = _round2(taxable * (safeTaxPercent / 100));
    final grandTotal = _round2(taxable + taxAmount);
    final safePaid = _round2(paidAmount < 0 ? 0 : paidAmount);
    final balanceDue = _round2((grandTotal - safePaid).clamp(0, double.infinity));

    return BillTotals(
      subtotal: subtotal,
      discount: safeDiscount,
      taxAmount: taxAmount,
      grandTotal: grandTotal,
      paidAmount: safePaid,
      balanceDue: balanceDue,
    );
  }

  /// Builds a validated `upi://pay` URI matching the exact net bill amount.
  /// Returns `null` if UPI ID is invalid or amount is not positive.
  static String? buildUpiPaymentUri({
    required String upiId,
    required String payeeName,
    required double amount,
    String note = '',
  }) {
    final cleanUpi = upiId.trim();
    if (!_upiRegex.hasMatch(cleanUpi)) return null;
    if (!amount.isFinite || amount <= 0) return null;

    final formattedAmount = _round2(amount).toStringAsFixed(2);
    final cleanName = payeeName.trim().isEmpty ? 'Parlour' : payeeName.trim();
    final params = <String, String>{
      'pa': cleanUpi,
      'pn': cleanName,
      'am': formattedAmount,
      'cu': 'INR',
      if (note.trim().isNotEmpty) 'tn': note.trim(),
    };
    final query = params.entries
        .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
        .join('&');
    return 'upi://pay?$query';
  }
}

/// Prevents accidental double-taps from creating duplicate bills inside a short
/// cooldown window.
class DuplicateBillGuard {
  DuplicateBillGuard({this.window = const Duration(seconds: 60)});

  final Duration window;
  final Map<String, DateTime> _recent = {};

  String _fingerprint({
    required String customerName,
    required double total,
    required String servicesSummary,
  }) {
    final cleanName = customerName.trim().toLowerCase();
    final cleanServices = servicesSummary.trim().toLowerCase();
    return '$cleanName|${total.toStringAsFixed(2)}|$cleanServices';
  }

  bool isDuplicate({
    required String customerName,
    required double total,
    required String servicesSummary,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    _recent.removeWhere((_, at) => ts.difference(at) > window);
    final key = _fingerprint(
      customerName: customerName,
      total: total,
      servicesSummary: servicesSummary,
    );
    final prev = _recent[key];
    return prev != null && ts.difference(prev) <= window;
  }

  void record({
    required String customerName,
    required double total,
    required String servicesSummary,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final key = _fingerprint(
      customerName: customerName,
      total: total,
      servicesSummary: servicesSummary,
    );
    _recent[key] = ts;
  }
}
