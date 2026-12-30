import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:parlour_management_app/core/services/backup_export_service.dart';

void main() {
  group('BackupExportService', () {
    test('encodePrettyBackup includes schemaVersion and exportedAt', () {
      final encoded = BackupExportService.encodePrettyBackup({
        'customers': [
          {'name': 'Test Client'}
        ],
        'bills': [],
      });
      final decoded = jsonDecode(encoded) as Map<String, dynamic>;
      expect(decoded['schemaVersion'], 1);
      expect(decoded['exportedAt'], isA<String>());
      expect((decoded['customers'] as List).length, 1);
    });

    test('validateBackupJson accepts valid backup and counts records', () {
      final raw = jsonEncode({
        'customers': [{'name': 'A'}, {'name': 'B'}],
        'appointments': [{'id': 'APPT-1'}],
        'bills': [{'id': 'BILL-001'}],
        'services': [{'name': 'Threading'}],
        'purchases': [],
        'investments': [],
        'bankAccounts': [{'name': 'Cash'}],
        'settings': {'parlourName': 'Demo Parlour'},
      });

      final result = BackupExportService.validateBackupJson(raw);
      expect(result.isValid, isTrue);
      expect(result.errors, isEmpty);
      expect(result.customerCount, 2);
      expect(result.appointmentCount, 1);
      expect(result.billCount, 1);
      expect(result.serviceCount, 1);
      expect(result.bankAccountCount, 1);
    });

    test('validateBackupJson rejects empty or malformed JSON', () {
      expect(BackupExportService.validateBackupJson('').isValid, isFalse);
      expect(BackupExportService.validateBackupJson('{bad').isValid, isFalse);
      expect(BackupExportService.validateBackupJson('[]').isValid, isFalse);
    });

    test('validateBackupJson reports invalid collection types', () {
      final raw = jsonEncode({'customers': 'not-a-list', 'settings': 123});
      final result = BackupExportService.validateBackupJson(raw);
      expect(result.isValid, isFalse);
      expect(result.errors.length, 2);
    });

    test('stripSensitiveDefaults removes legacy PIN fields from settings', () {
      final cleaned = BackupExportService.stripSensitiveDefaults({
        'customers': [],
        'settings': {
          'parlourName': 'Demo',
          'ownerPin': 'legacy',
          'staffPin': 'legacy',
        },
      });
      final settings = cleaned['settings'] as Map<String, dynamic>;
      expect(settings.containsKey('ownerPin'), isFalse);
      expect(settings.containsKey('staffPin'), isFalse);
      expect(settings['parlourName'], 'Demo');
    });
  });
}
