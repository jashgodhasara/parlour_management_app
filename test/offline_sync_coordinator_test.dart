import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:parlour_management_app/core/services/offline_sync_coordinator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OfflineSyncCoordinator', () {
    test('persists pendingSync on offline edit and clears on sync success',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final coordinator = OfflineSyncCoordinator();
      await coordinator.markLocalChange(prefs);
      expect(coordinator.pendingSync, isTrue);
      expect(
        prefs.getBool(OfflineSyncCoordinator.pendingSyncKey),
        isTrue,
      );

      expect(coordinator.beginSync(), isTrue);
      expect(coordinator.isSyncing, isTrue);

      coordinator.markSyncFailure(Exception('Network unreachable'));
      expect(coordinator.isSyncing, isFalse);
      expect(coordinator.isOnline, isFalse);
      expect(coordinator.pendingSync, isTrue);

      // Simulate app restart while offline: pendingSync must still be true.
      final restored = OfflineSyncCoordinator();
      await restored.loadFromPrefs(prefs);
      expect(restored.pendingSync, isTrue);

      // Simulate reconnection & sync success.
      expect(restored.beginSync(), isTrue);
      await restored.markSyncSuccess(prefs);
      expect(restored.pendingSync, isFalse);
      expect(restored.isOnline, isTrue);
      expect(restored.lastSyncedAt, isNotNull);
      expect(
        prefs.getBool(OfflineSyncCoordinator.pendingSyncKey),
        isFalse,
      );
    });

    test('queues follow-up sync when edited during active upload', () {
      final coordinator = OfflineSyncCoordinator();
      expect(coordinator.beginSync(), isTrue);
      expect(coordinator.beginSync(), isFalse);
      expect(coordinator.queuedResync, isTrue);
    });
  });
}
