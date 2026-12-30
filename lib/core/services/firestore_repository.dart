import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

/// Pure planning helper for converting a legacy single-JSON backup payload
/// into separate per-record Firestore documents. Tested in unit tests without
/// requiring a live Firebase connection.
class MigrationPlan {
  const MigrationPlan({
    required this.customers,
    required this.appointments,
    required this.bills,
    required this.services,
    required this.purchases,
    required this.investments,
    required this.bankAccounts,
    required this.generalSettings,
    required this.greenApiSettings,
  });

  final Map<String, Map<String, dynamic>> customers;
  final Map<String, Map<String, dynamic>> appointments;
  final Map<String, Map<String, dynamic>> bills;
  final Map<String, Map<String, dynamic>> services;
  final Map<String, Map<String, dynamic>> purchases;
  final Map<String, Map<String, dynamic>> investments;
  final Map<String, Map<String, dynamic>> bankAccounts;
  final Map<String, dynamic> generalSettings;
  final Map<String, dynamic> greenApiSettings;

  int get totalRecords =>
      customers.length +
      appointments.length +
      bills.length +
      services.length +
      purchases.length +
      investments.length +
      bankAccounts.length;

  static String _safeDocId(String raw, String fallbackPrefix, int index) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    if (cleaned.isEmpty) return '${fallbackPrefix}_$index';
    return cleaned.length > 100 ? cleaned.substring(0, 100) : cleaned;
  }

  static MigrationPlan fromLegacyPayload(Map<String, dynamic> payload) {
    final customers = <String, Map<String, dynamic>>{};
    final appointments = <String, Map<String, dynamic>>{};
    final bills = <String, Map<String, dynamic>>{};
    final services = <String, Map<String, dynamic>>{};
    final purchases = <String, Map<String, dynamic>>{};
    final investments = <String, Map<String, dynamic>>{};
    final bankAccounts = <String, Map<String, dynamic>>{};

    void mapList(
      String key,
      Map<String, Map<String, dynamic>> target,
      String prefix,
    ) {
      final list = payload[key];
      if (list is! List) return;
      for (var i = 0; i < list.length; i++) {
        final item = list[i];
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final rawId = (map['id'] ?? map['invoiceId'] ?? map['name'] ?? '').toString();
        final docId = _safeDocId(rawId, prefix, i);
        map['id'] = docId;
        target[docId] = map;
      }
    }

    mapList('customers', customers, 'cust');
    mapList('appointments', appointments, 'appt');
    mapList('bills', bills, 'bill');
    mapList('services', services, 'svc');
    mapList('purchases', purchases, 'pur');
    mapList('investments', investments, 'inv');
    mapList('bankAccounts', bankAccounts, 'bank');

    final rawSettings = payload['settings'] is Map
        ? Map<String, dynamic>.from(payload['settings'] as Map)
        : <String, dynamic>{};

    // Split Admin-only Green API settings into their own protected document.
    final greenApiSettings = <String, dynamic>{
      'greenApiUrl': (rawSettings.remove('greenApiUrl') ?? '').toString(),
      'greenApiInstanceId':
          (rawSettings.remove('greenApiInstanceId') ?? '').toString(),
      'greenApiToken': (rawSettings.remove('greenApiToken') ?? '').toString(),
    };

    // Never migrate legacy local PIN fields.
    rawSettings.remove('ownerPin');
    rawSettings.remove('staffPin');

    return MigrationPlan(
      customers: customers,
      appointments: appointments,
      bills: bills,
      services: services,
      purchases: purchases,
      investments: investments,
      bankAccounts: bankAccounts,
      generalSettings: rawSettings,
      greenApiSettings: greenApiSettings,
    );
  }
}

/// Shared Cloud Firestore repository with offline persistence (Phase 2).
/// Stores every entity as a separate document under `parlours/{parlourId}/...`
/// instead of a single JSON blob.
class FirestoreRepository {
  FirestoreRepository({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  /// Enables offline persistence on Web (IndexedDB) and mobile (SQLite cache).
  Future<void> enableOfflinePersistence() async {
    try {
      _firestore.settings = const Settings(
        persistenceEnabled: true,
        cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Firestore persistence notice: $e');
      }
    }
  }

  DocumentReference<Map<String, dynamic>> _parlourDoc(String parlourId) =>
      _firestore.collection('parlours').doc(parlourId);

  CollectionReference<Map<String, dynamic>> customers(String parlourId) =>
      _parlourDoc(parlourId).collection('customers');

  CollectionReference<Map<String, dynamic>> appointments(String parlourId) =>
      _parlourDoc(parlourId).collection('appointments');

  CollectionReference<Map<String, dynamic>> bills(String parlourId) =>
      _parlourDoc(parlourId).collection('bills');

  CollectionReference<Map<String, dynamic>> billHistory(
    String parlourId,
    String billId,
  ) =>
      bills(parlourId).doc(billId).collection('history');

  CollectionReference<Map<String, dynamic>> services(String parlourId) =>
      _parlourDoc(parlourId).collection('services');

  CollectionReference<Map<String, dynamic>> purchases(String parlourId) =>
      _parlourDoc(parlourId).collection('purchases');

  CollectionReference<Map<String, dynamic>> investments(String parlourId) =>
      _parlourDoc(parlourId).collection('investments');

  CollectionReference<Map<String, dynamic>> bankAccounts(String parlourId) =>
      _parlourDoc(parlourId).collection('bankAccounts');

  CollectionReference<Map<String, dynamic>> members(String parlourId) =>
      _parlourDoc(parlourId).collection('members');

  DocumentReference<Map<String, dynamic>> generalSettings(String parlourId) =>
      _parlourDoc(parlourId).collection('settings').doc('general');

  DocumentReference<Map<String, dynamic>> greenApiSettings(String parlourId) =>
      _parlourDoc(parlourId).collection('settings').doc('greenApi');

  /// Non-destructive batch migration from a validated legacy JSON backup
  /// into separate Firestore documents. Never deletes the local source data.
  Future<int> migrateLegacyBackup({
    required String parlourId,
    required Map<String, dynamic> legacyPayload,
    required String actorUid,
    required String actorEmail,
  }) async {
    final plan = MigrationPlan.fromLegacyPayload(legacyPayload);
    final nowIso = DateTime.now().toIso8601String();
    var written = 0;

    Future<void> writeMap(
      CollectionReference<Map<String, dynamic>> col,
      Map<String, Map<String, dynamic>> docs,
    ) async {
      final entries = docs.entries.toList();
      for (var i = 0; i < entries.length; i += 400) {
        final batch = _firestore.batch();
        final chunk = entries.sublist(
          i,
          (i + 400) > entries.length ? entries.length : i + 400,
        );
        for (final entry in chunk) {
          final data = Map<String, dynamic>.from(entry.value)
            ..['updatedAt'] = nowIso
            ..['updatedBy'] = actorUid;
          batch.set(col.doc(entry.key), data, SetOptions(merge: true));
          written++;
        }
        await batch.commit();
      }
    }

    await writeMap(customers(parlourId), plan.customers);
    await writeMap(appointments(parlourId), plan.appointments);
    await writeMap(bills(parlourId), plan.bills);
    await writeMap(services(parlourId), plan.services);
    await writeMap(purchases(parlourId), plan.purchases);
    await writeMap(investments(parlourId), plan.investments);
    await writeMap(bankAccounts(parlourId), plan.bankAccounts);

    if (plan.generalSettings.isNotEmpty) {
      await generalSettings(parlourId).set({
        ...plan.generalSettings,
        'migratedAt': nowIso,
        'migratedBy': actorEmail,
      }, SetOptions(merge: true));
      written++;
    }

    if (plan.greenApiSettings.values.any((v) => v.toString().isNotEmpty)) {
      await greenApiSettings(parlourId).set({
        ...plan.greenApiSettings,
        'updatedAt': nowIso,
        'updatedBy': actorUid,
      }, SetOptions(merge: true));
      written++;
    }

    return written;
  }

  /// Streams all records in a parlour collection for live cross-device sync.
  Stream<List<Map<String, dynamic>>> watchCollection(
    CollectionReference<Map<String, dynamic>> collection,
  ) {
    return collection.snapshots().map(
          (snap) => snap.docs
              .map((doc) => <String, dynamic>{'id': doc.id, ...doc.data()})
              .toList(),
        );
  }

  /// Upserts a single document with server metadata for reliable offline sync.
  Future<void> upsertRecord({
    required CollectionReference<Map<String, dynamic>> collection,
    required String docId,
    required Map<String, dynamic> data,
    required String actorUid,
  }) {
    final payload = Map<String, dynamic>.from(data)
      ..['id'] = docId
      ..['updatedAt'] = DateTime.now().toIso8601String()
      ..['updatedBy'] = actorUid;
    return collection.doc(docId).set(payload, SetOptions(merge: true));
  }

  /// Loads a full snapshot of parlour collections for backup or device bootstrap.
  Future<Map<String, dynamic>> exportCollectionsSnapshot(
    String parlourId, {
    bool includeAdminOnly = true,
  }) async {
    Future<List<Map<String, dynamic>>> readAll(
      CollectionReference<Map<String, dynamic>> col,
    ) async {
      final snap = await col.get();
      return snap.docs
          .map((d) => <String, dynamic>{'id': d.id, ...d.data()})
          .toList();
    }

    final result = <String, dynamic>{
      'schemaVersion': 2,
      'exportedAt': DateTime.now().toIso8601String(),
      'customers': await readAll(customers(parlourId)),
      'appointments': await readAll(appointments(parlourId)),
      'bills': await readAll(bills(parlourId)),
      'services': await readAll(services(parlourId)),
    };
    if (includeAdminOnly) {
      result['purchases'] = await readAll(purchases(parlourId));
      result['investments'] = await readAll(investments(parlourId));
      result['bankAccounts'] = await readAll(bankAccounts(parlourId));
    }
    final settingsSnap = await generalSettings(parlourId).get();
    if (settingsSnap.exists && settingsSnap.data() != null) {
      result['settings'] = settingsSnap.data();
    }
    return result;
  }

  /// Appends an immutable audit event to a bill's history subcollection.
  Future<void> logBillEvent({
    required String parlourId,
    required String billId,
    required String action, // 'created' | 'edited' | 'cancelled'
    required String byUid,
    required String byEmail,
    String reason = '',
    Map<String, dynamic> summary = const {},
  }) {
    return billHistory(parlourId, billId).add({
      'action': action,
      'byUid': byUid,
      'byEmail': byEmail,
      'reason': reason,
      'summary': summary,
      'at': FieldValue.serverTimestamp(),
    });
  }
}
