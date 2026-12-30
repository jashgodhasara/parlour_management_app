import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:parlour_management_app/core/services/jwt_auth_service.dart';
import 'package:parlour_management_app/core/services/user_profile_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _buildFakeJwt({
  required Map<String, dynamic> payload,
  Map<String, dynamic> header = const {'alg': 'RS256', 'typ': 'JWT'},
}) {
  String encode(Map<String, dynamic> map) =>
      base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
  return '${encode(header)}.${encode(payload)}.signature_bytes';
}

void main() {
  group('JwtTokenUtils', () {
    test('validates 3-part JWT structure', () {
      final token = _buildFakeJwt(payload: {'sub': 'u1', 'email': 'a@b.com'});
      expect(JwtTokenUtils.isValidStructure(token), isTrue);
      expect(JwtTokenUtils.isValidStructure('not-a-jwt'), isFalse);
      expect(JwtTokenUtils.isValidStructure('a.b'), isFalse);
      expect(JwtTokenUtils.isValidStructure('a..c'), isFalse);
      expect(JwtTokenUtils.isValidStructure(''), isFalse);
    });

    test('parses claims and detects expiry accurately', () {
      final futureExp = DateTime.now()
              .toUtc()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch ~/
          1000;
      final pastExp = DateTime.now()
              .toUtc()
              .subtract(const Duration(hours: 1))
              .millisecondsSinceEpoch ~/
          1000;

      final validToken = _buildFakeJwt(payload: {
        'sub': 'user_123',
        'email': 'owner@parlour.com',
        'exp': futureExp,
        'role': 'admin',
        'developer': false,
      });
      final parsed = JwtTokenUtils.parse(validToken);
      expect(parsed, isNotNull);
      expect(parsed!.subject, 'user_123');
      expect(parsed.email, 'owner@parlour.com');
      expect(parsed.role, 'admin');
      expect(JwtTokenUtils.isExpired(validToken), isFalse);

      final expiredToken = _buildFakeJwt(payload: {
        'sub': 'user_123',
        'exp': pastExp,
      });
      expect(JwtTokenUtils.isExpired(expiredToken), isTrue);
    });
  });

  group('LoginIdentifierValidator', () {
    test('accepts valid email addresses', () {
      expect(LoginIdentifierValidator.validate('owner@example.com'), isNull);
      expect(LoginIdentifierValidator.validate('  Staff.1@gmail.com  '), isNull);
      expect(LoginIdentifierValidator.isEmail('owner@example.com'), isTrue);
    });

    test('accepts valid usernames and full names', () {
      expect(LoginIdentifierValidator.validate('admin01'), isNull);
      expect(LoginIdentifierValidator.validate('nupur.staff'), isNull);
      expect(LoginIdentifierValidator.validate('user_2026-a'), isNull);
      expect(LoginIdentifierValidator.validate('Jash Godhasara'), isNull);
      expect(LoginIdentifierValidator.isValidUsername('admin01'), isTrue);
    });

    test('rejects invalid emails and usernames', () {
      expect(LoginIdentifierValidator.validate(''), isNotNull);
      expect(LoginIdentifierValidator.validate('ab'), isNotNull);
      expect(LoginIdentifierValidator.validate('bad@'), isNotNull);
      expect(LoginIdentifierValidator.validate('bad@domain'), isNotNull);
      expect(LoginIdentifierValidator.validate('bad!name'), isNotNull);
    });
  });

  group('JwtAuthService session & username alias', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('saves, restores, and clears JWT session', () async {
      final futureExp = DateTime.now()
              .toUtc()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch ~/
          1000;
      final token = _buildFakeJwt(payload: {
        'sub': 'uid_abc',
        'email': 'dipa@example.com',
        'exp': futureExp,
      });

      final saved = await JwtAuthService.saveSession(
        idToken: token,
        refreshToken: 'refresh_xyz',
        username: 'admin01',
        roleName: 'owner',
      );
      expect(saved.authorizationHeader, 'Bearer $token');
      expect(JwtAuthService.hasValidSession, isTrue);

      final resolved = await JwtAuthService.resolveEmail(identifier: 'admin01');
      expect(resolved, 'dipa@example.com');

      final restored = await JwtAuthService.restoreSession(firebaseApiKey: '');
      expect(restored, isNotNull);
      expect(restored!.uid, 'uid_abc');
      expect(restored.roleName, 'owner');

      await JwtAuthService.clearSession();
      expect(JwtAuthService.hasValidSession, isFalse);
      final afterClear =
          await JwtAuthService.restoreSession(firebaseApiKey: '');
      expect(afterClear, isNull);
    });
  });

  group('UserProfileService QA', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('creates profile on first name login and rejects wrong password later',
        () async {
      final first = await UserProfileService.signInOrCreateProfile(
        name: 'jashdev',
        password: 'MyPassword1',
        roleName: 'developer',
      );
      expect(first.success, isTrue);
      expect(first.isNewProfile, isTrue);
      expect(first.session, isNotNull);
      expect(first.session!.isValid, isTrue);

      final wrong = await UserProfileService.signInOrCreateProfile(
        name: 'jashdev',
        password: 'WrongPassword',
        roleName: 'developer',
      );
      expect(wrong.success, isFalse);

      final ok = await UserProfileService.signInOrCreateProfile(
        name: 'jashdev',
        password: 'MyPassword1',
        roleName: 'developer',
      );
      expect(ok.success, isTrue);
      expect(ok.isNewProfile, isFalse);
    });

    test('updates profile details and requires current password to change password',
        () async {
      await UserProfileService.signInOrCreateProfile(
        name: 'admin01',
        password: 'OldPassword1',
        roleName: 'owner',
      );

      final missingCurrent = await UserProfileService.updateProfile(
        originalUsername: 'admin01',
        newUsername: 'admin01',
        displayName: 'Parlour Admin',
        email: 'admin@parlour.com',
        phone: '9999999999',
        currentPassword: '',
        newPassword: 'NewPassword2',
      );
      expect(missingCurrent.success, isFalse);

      final wrongCurrent = await UserProfileService.updateProfile(
        originalUsername: 'admin01',
        newUsername: 'admin01',
        displayName: 'Parlour Admin',
        email: 'admin@parlour.com',
        phone: '9999999999',
        currentPassword: 'WrongPassword',
        newPassword: 'NewPassword2',
      );
      expect(wrongCurrent.success, isFalse);

      final updated = await UserProfileService.updateProfile(
        originalUsername: 'admin01',
        newUsername: 'admin_pro',
        displayName: 'Parlour Admin',
        email: 'admin@parlour.com',
        phone: '9999999999',
        currentPassword: 'OldPassword1',
        newPassword: 'NewPassword2',
      );
      expect(updated.success, isTrue);
      expect(updated.profile!.username, 'admin_pro');
      expect(updated.profile!.displayName, 'Parlour Admin');
      expect(updated.profile!.email, 'admin@parlour.com');

      final loginNew = await UserProfileService.signInOrCreateProfile(
        name: 'admin_pro',
        password: 'NewPassword2',
        roleName: 'owner',
      );
      expect(loginNew.success, isTrue);

      final resolved =
          await JwtAuthService.resolveEmail(identifier: 'admin_pro');
      expect(resolved, 'admin@parlour.com');
    });

    test('syncFromFirebaseSession uses matching salt and hash', () async {
      final futureExp = DateTime.now()
              .toUtc()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch ~/
          1000;
      final token = _buildFakeJwt(payload: {
        'sub': 'fb_uid_1',
        'email': 'owner@fb.com',
        'exp': futureExp,
      });
      final session = await JwtAuthService.saveSession(
        idToken: token,
        uid: 'fb_uid_1',
        email: 'owner@fb.com',
        roleName: 'owner',
        provider: 'password',
      );
      final profile = await UserProfileService.syncFromFirebaseSession(
        session: session,
      );
      expect(profile.email, 'owner@fb.com');
      expect(profile.salt.isNotEmpty, isTrue);
      expect(profile.passwordHash.isNotEmpty, isTrue);
    });

    test('provisioned client can log in with either username or linked email',
        () async {
      final prov = await UserProfileService.provisionClientAccount(
        username: 'Deep',
        displayName: 'Deep Patel',
        password: 'ClientPass@1',
        roleName: 'owner',
        email: 'deep@anandparlour.com',
        phone: '9726041280',
      );
      expect(prov.success, isTrue);

      final byUsername = await UserProfileService.getProfile('deep');
      expect(byUsername, isNotNull);
      final loginUser = await UserProfileService.signInExistingProfile(
        profile: byUsername!,
        password: 'ClientPass@1',
      );
      expect(loginUser.success, isTrue);
      expect(loginUser.session!.roleName, 'owner');

      final byEmail =
          await UserProfileService.getProfileByEmail('DEEP@anandparlour.com');
      expect(byEmail, isNotNull);
      final loginEmail = await UserProfileService.signInExistingProfile(
        profile: byEmail!,
        password: 'ClientPass@1',
      );
      expect(loginEmail.success, isTrue);
      expect(loginEmail.session!.username, 'deep');

      final wrongPass = await UserProfileService.signInExistingProfile(
        profile: byEmail,
        password: 'WrongPassword',
      );
      expect(wrongPass.success, isFalse);
    });
  });
}
