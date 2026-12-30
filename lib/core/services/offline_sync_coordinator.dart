import 'package:shared_preferences/shared_preferences.dart';

/// Tracks local-first edits and ensures offline changes are persisted and
/// automatically retried until synced to the cloud.
class OfflineSyncCoordinator {
  static const pendingSyncKey = 'parlour_pending_cloud_sync_v1';
  static const lastSyncAtKey = 'parlour_last_cloud_sync_at_v1';

  bool pendingSync = false;
  bool isSyncing = false;
  bool isOnline = true;
  bool queuedResync = false;
  DateTime? lastSyncedAt;
  String? lastError;

  Future<void> loadFromPrefs([SharedPreferences? prefs]) async {
    final sp = prefs ?? await SharedPreferences.getInstance();
    pendingSync = sp.getBool(pendingSyncKey) ?? false;
    final rawTs = sp.getString(lastSyncAtKey);
    if (rawTs != null && rawTs.isNotEmpty) {
      lastSyncedAt = DateTime.tryParse(rawTs);
    }
  }

  Future<void> markLocalChange([SharedPreferences? prefs]) async {
    pendingSync = true;
    final sp = prefs ?? await SharedPreferences.getInstance();
    await sp.setBool(pendingSyncKey, true);
  }

  bool beginSync() {
    if (isSyncing) {
      queuedResync = true;
      return false;
    }
    isSyncing = true;
    queuedResync = false;
    return true;
  }

  Future<void> markSyncSuccess([SharedPreferences? prefs]) async {
    isSyncing = false;
    isOnline = true;
    pendingSync = false;
    lastError = null;
    final now = DateTime.now();
    lastSyncedAt = now;
    final sp = prefs ?? await SharedPreferences.getInstance();
    await sp.setBool(pendingSyncKey, false);
    await sp.setString(lastSyncAtKey, now.toIso8601String());
  }

  void markSyncFailure(Object error) {
    isSyncing = false;
    isOnline = false;
    pendingSync = true;
    lastError = error.toString();
  }
}
