class ExistingBookingSlot {
  const ExistingBookingSlot({
    required this.dateKey,
    required this.startMinutes,
    required this.durationMinutes,
    this.status = 'Pending',
  });

  final String dateKey; // YYYY-MM-DD
  final int startMinutes;
  final int durationMinutes;
  final String status;

  bool get isActive => status.trim().toLowerCase() != 'cancelled';
}

/// Duration-aware slot overlap, opening hours, closed day, and booking window
/// validation shared across appointments and online booking.
class BookingSlotPolicy {
  BookingSlotPolicy._();

  /// Parses `"10:30 AM"`, `"2:00 PM"`, or `"14:30"` into minutes since midnight.
  /// Returns `null` for invalid strings.
  static int? parseTimeToMinutes(String raw) {
    final s = raw.trim().toUpperCase();
    if (s.isEmpty) return null;

    final match12 = RegExp(r'^(\d{1,2}):(\d{2})\s*(AM|PM)$').firstMatch(s);
    if (match12 != null) {
      var hour = int.tryParse(match12.group(1)!);
      final minute = int.tryParse(match12.group(2)!);
      final period = match12.group(3)!;
      if (hour == null || minute == null) return null;
      if (hour < 1 || hour > 12 || minute < 0 || minute > 59) return null;
      if (period == 'AM') {
        hour = hour == 12 ? 0 : hour;
      } else {
        hour = hour == 12 ? 12 : hour + 12;
      }
      return hour * 60 + minute;
    }

    final match24 = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(s);
    if (match24 != null) {
      final hour = int.tryParse(match24.group(1)!);
      final minute = int.tryParse(match24.group(2)!);
      if (hour == null || minute == null) return null;
      if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
      return hour * 60 + minute;
    }

    return null;
  }

  /// Formats minutes since midnight into `"10:30 AM"` / `"02:00 PM"`.
  static String formatMinutes(int minutes) {
    final clamped = minutes % (24 * 60);
    final h24 = clamped ~/ 60;
    final m = clamped % 60;
    final period = h24 < 12 ? 'AM' : 'PM';
    final h12 = h24 == 0 ? 12 : (h24 > 12 ? h24 - 12 : h24);
    return '${h12.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')} $period';
  }

  /// True iff half-open intervals `[startA, startA + durA)` and
  /// `[startB, startB + durB)` overlap. Back-to-back slots do NOT overlap.
  static bool rangesOverlap({
    required int startA,
    required int durationA,
    required int startB,
    required int durationB,
  }) {
    if (durationA <= 0 || durationB <= 0) return false;
    final endA = startA + durationA;
    final endB = startB + durationB;
    return startA < endB && startB < endA;
  }

  /// Returns `true` when the service fits completely within opening hours.
  static bool fitsOpeningHours({
    required int startMinutes,
    required int durationMinutes,
    required int openMinutes,
    required int closeMinutes,
  }) {
    if (durationMinutes <= 0) return false;
    return startMinutes >= openMinutes &&
        (startMinutes + durationMinutes) <= closeMinutes;
  }

  /// Validates date against today, advance booking window, and optional closed weekday.
  static String? validateBookingDate({
    required DateTime date,
    required DateTime today,
    int maxAdvanceDays = 30,
    int? closedWeekday, // e.g. DateTime.monday (1..7)
  }) {
    final target = DateTime(date.year, date.month, date.day);
    final base = DateTime(today.year, today.month, today.day);
    if (target.isBefore(base)) {
      return 'Cannot book a date in the past.';
    }
    if (target.difference(base).inDays > maxAdvanceDays) {
      return 'Bookings are open up to $maxAdvanceDays days in advance.';
    }
    if (closedWeekday != null && target.weekday == closedWeekday) {
      return 'The parlour is closed on this day.';
    }
    return null;
  }

  /// Returns the first active conflicting booking on [dateKey], or `null` if free.
  static ExistingBookingSlot? findConflict({
    required String dateKey,
    required int startMinutes,
    required int durationMinutes,
    required List<ExistingBookingSlot> existing,
  }) {
    for (final slot in existing) {
      if (!slot.isActive || slot.dateKey != dateKey) continue;
      if (rangesOverlap(
        startA: startMinutes,
        durationA: durationMinutes,
        startB: slot.startMinutes,
        durationB: slot.durationMinutes,
      )) {
        return slot;
      }
    }
    return null;
  }

  /// Filters [candidateStartMinutes] down to slots that fit opening hours
  /// and do not overlap any active booking for [durationMinutes].
  static List<int> availableSlots({
    required String dateKey,
    required List<int> candidateStartMinutes,
    required int durationMinutes,
    required List<ExistingBookingSlot> existing,
    required int openMinutes,
    required int closeMinutes,
  }) {
    return candidateStartMinutes.where((start) {
      if (!fitsOpeningHours(
        startMinutes: start,
        durationMinutes: durationMinutes,
        openMinutes: openMinutes,
        closeMinutes: closeMinutes,
      )) {
        return false;
      }
      return findConflict(
            dateKey: dateKey,
            startMinutes: start,
            durationMinutes: durationMinutes,
            existing: existing,
          ) ==
          null;
    }).toList();
  }
}
