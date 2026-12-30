import 'dart:convert';

class BackupValidationResult {
  const BackupValidationResult({
    required this.isValid,
    required this.data,
    required this.errors,
    this.customerCount = 0,
    this.appointmentCount = 0,
    this.billCount = 0,
    this.serviceCount = 0,
    this.purchaseCount = 0,
    this.investmentCount = 0,
    this.bankAccountCount = 0,
  });

  final bool isValid;
  final Map<String, dynamic> data;
  final List<String> errors;
  final int customerCount;
  final int appointmentCount;
  final int billCount;
  final int serviceCount;
  final int purchaseCount;
  final int investmentCount;
  final int bankAccountCount;
}

class BackupExportService {
  static String encodePrettyBackup(Map<String, dynamic> payload) {
    final normalized = Map<String, dynamic>.from(payload);
    normalized.putIfAbsent('schemaVersion', () => 1);
    normalized['exportedAt'] = DateTime.now().toIso8601String();
    return const JsonEncoder.withIndent('  ').convert(normalized);
  }

  /// Validates an imported JSON backup string without mutating or deleting data.
  static BackupValidationResult validateBackupJson(String rawJson) {
    if (rawJson.trim().isEmpty) {
      return const BackupValidationResult(
        isValid: false,
        data: {},
        errors: ['Backup file is empty.'],
      );
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (e) {
      return BackupValidationResult(
        isValid: false,
        data: const {},
        errors: ['Invalid JSON format: $e'],
      );
    }

    if (decoded is! Map) {
      return const BackupValidationResult(
        isValid: false,
        data: {},
        errors: ['Backup root must be a JSON object.'],
      );
    }

    final map = Map<String, dynamic>.from(decoded);
    final errors = <String>[];

    int countList(String key) {
      final v = map[key];
      if (v == null) return 0;
      if (v is! List) {
        errors.add('Field "$key" must be a list.');
        return 0;
      }
      return v.length;
    }

    final customers = countList('customers');
    final appointments = countList('appointments');
    final bills = countList('bills');
    final services = countList('services');
    final purchases = countList('purchases');
    final investments = countList('investments');
    final bankAccounts = countList('bankAccounts');

    if (map.containsKey('settings') && map['settings'] != null && map['settings'] is! Map) {
      errors.add('Field "settings" must be an object.');
    }

    return BackupValidationResult(
      isValid: errors.isEmpty,
      data: map,
      errors: errors,
      customerCount: customers,
      appointmentCount: appointments,
      billCount: bills,
      serviceCount: services,
      purchaseCount: purchases,
      investmentCount: investments,
      bankAccountCount: bankAccounts,
    );
  }

  /// Ensures a migrated payload never carries hardcoded default secrets.
  static Map<String, dynamic> stripSensitiveDefaults(Map<String, dynamic> payload) {
    final copy = Map<String, dynamic>.from(payload);
    final settings = copy['settings'];
    if (settings is Map) {
      final s = Map<String, dynamic>.from(settings);
      s.remove('ownerPin');
      s.remove('staffPin');
      copy['settings'] = s;
    }
    return copy;
  }
}
