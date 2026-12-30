import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:parlour_management_app/core/services/user_profile_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UserProfileService Admin Account Management', () {
    test('creates, disables, blocks login, resets password, and deletes account',
        () async {
      SharedPreferences.setMockInitialValues({});

      final created = await UserProfileService.provisionClientAccount(
        username: 'staff_maya',
        displayName: 'Maya Patel',
        password: 'Pass@123',
        roleName: 'staff',
        email: 'maya@example.com',
      );
      expect(created.success, isTrue);
      expect(created.profile?.effectiveUserId, 'usr_staff_maya');
      expect(created.profile?.isActive, isTrue);

      final profiles = await UserProfileService.listProfiles();
      expect(profiles.length, 1);

      // Disable account -> login must fail.
      await UserProfileService.setAccountActive(
        username: 'staff_maya',
        isActive: false,
      );
      final blocked = await UserProfileService.signInExistingProfile(
        profile: (await UserProfileService.getProfile('staff_maya'))!,
        password: 'Pass@123',
      );
      expect(blocked.success, isFalse);
      expect(blocked.errorMessage, contains('disabled'));

      // Re-enable + reset password -> login succeeds with new password & updates lastLoginAt.
      await UserProfileService.setAccountActive(
        username: 'staff_maya',
        isActive: true,
      );
      await UserProfileService.adminResetPassword(
        username: 'staff_maya',
        newPassword: 'NewPass@456',
      );
      final ok = await UserProfileService.signInExistingProfile(
        profile: (await UserProfileService.getProfile('staff_maya'))!,
        password: 'NewPass@456',
      );
      expect(ok.success, isTrue);
      expect(ok.profile?.lastLoginAt, isNotNull);

      // Delete account.
      final deleted = await UserProfileService.deleteProfile('staff_maya');
      expect(deleted, isTrue);
      expect(await UserProfileService.listProfiles(), isEmpty);
    });
  });
}
