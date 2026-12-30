import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'jwt_auth_service.dart';

class UserProfile {
  const UserProfile({
    required this.username,
    required this.displayName,
    required this.roleName,
    required this.passwordHash,
    required this.salt,
    this.userId = '',
    this.isActive = true,
    this.lastLoginAt,
    this.email = '',
    this.phone = '',
    this.updatedAt,
  });

  final String username;
  final String displayName;
  final String roleName; // 'owner' | 'staff' | 'developer'
  final String passwordHash;
  final String salt;
  final String userId;
  final bool isActive;
  final DateTime? lastLoginAt;
  final String email;
  final String phone;
  final DateTime? updatedAt;

  String get effectiveUserId =>
      userId.trim().isNotEmpty ? userId.trim() : 'usr_$username';

  UserProfile copyWith({
    String? username,
    String? displayName,
    String? roleName,
    String? passwordHash,
    String? salt,
    String? userId,
    bool? isActive,
    DateTime? lastLoginAt,
    String? email,
    String? phone,
    DateTime? updatedAt,
  }) {
    return UserProfile(
      username: username ?? this.username,
      displayName: displayName ?? this.displayName,
      roleName: roleName ?? this.roleName,
      passwordHash: passwordHash ?? this.passwordHash,
      salt: salt ?? this.salt,
      userId: userId ?? this.userId,
      isActive: isActive ?? this.isActive,
      lastLoginAt: lastLoginAt ?? this.lastLoginAt,
      email: email ?? this.email,
      phone: phone ?? this.phone,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'username': username,
        'displayName': displayName,
        'roleName': roleName,
        'passwordHash': passwordHash,
        'salt': salt,
        'userId': effectiveUserId,
        'isActive': isActive,
        if (lastLoginAt != null) 'lastLoginAt': lastLoginAt!.toIso8601String(),
        'email': email,
        'phone': phone,
        'updatedAt': (updatedAt ?? DateTime.now()).toIso8601String(),
      };

  static UserProfile? fromJson(Map<String, dynamic> json) {
    final username = (json['username'] as String?)?.trim().toLowerCase() ?? '';
    final passwordHash = (json['passwordHash'] as String?) ?? '';
    final salt = (json['salt'] as String?) ?? '';
    if (username.isEmpty || passwordHash.isEmpty || salt.isEmpty) return null;
    return UserProfile(
      username: username,
      displayName: ((json['displayName'] as String?) ?? username).trim(),
      roleName: (json['roleName'] as String?) ?? 'owner',
      passwordHash: passwordHash,
      salt: salt,
      userId: ((json['userId'] as String?) ?? 'usr_$username').trim(),
      isActive: json['isActive'] is bool ? (json['isActive'] as bool) : true,
      lastLoginAt: DateTime.tryParse((json['lastLoginAt'] as String?) ?? ''),
      email: (json['email'] as String?) ?? '',
      phone: (json['phone'] as String?) ?? '',
      updatedAt: DateTime.tryParse((json['updatedAt'] as String?) ?? ''),
    );
  }
}

class ProfileAuthResult {
  const ProfileAuthResult({
    required this.success,
    this.profile,
    this.session,
    this.isNewProfile = false,
    this.errorMessage,
  });

  final bool success;
  final UserProfile? profile;
  final JwtSession? session;
  final bool isNewProfile;
  final String? errorMessage;
}

/// Manages local personal user profiles (name/username, email, phone, password)
/// so users can sign in directly with their own name + password and update
/// their profile anytime from the Personal Profile page.
class UserProfileService {
  UserProfileService._();

  static const _profilesKey = 'parlour_pro_user_profiles_v1';
  static const _activeUsernameKey = 'parlour_pro_active_username_v1';

  static String normalizeUsername(String input) => input.trim().toLowerCase();

  static String _generateSalt() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return base64Url.encode(bytes);
  }

  /// 32-bit safe multiplication that produces identical results on both
  /// Dart VM and Flutter Web (JavaScript 53-bit float integers).
  static int _mul32(int a, int b) {
    final ah = (a >>> 16) & 0xffff;
    final al = a & 0xffff;
    final bh = (b >>> 16) & 0xffff;
    final bl = b & 0xffff;
    return ((al * bl) + (((ah * bl + al * bh) & 0xffff) << 16)) & 0xffffffff;
  }

  /// Pure-Dart salted iterative hash so passwords are never stored in plaintext.
  static String _hashPassword(String password, String salt) {
    final input = utf8.encode('$salt::$password::parlour_pro_v1');
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (var round = 0; round < 64; round++) {
      for (final b in input) {
        h1 ^= (b + round) & 0xff;
        h1 = _mul32(h1, 0x01000193);
        h2 ^= ((b << 3) ^ h1 ^ round) & 0xff;
        h2 = _mul32(h2, 0x85ebca6b);
      }
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  /// Legacy hash compatibility so profiles created before the `_mul32` fix
  /// can still sign in and automatically upgrade their stored hash.
  static String _hashPasswordLegacy(String password, String salt) {
    final input = utf8.encode('$salt::$password::parlour_pro_v1');
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (var round = 0; round < 64; round++) {
      for (final b in input) {
        h1 ^= (b + round) & 0xff;
        h1 = (h1 * 0x01000193) & 0xffffffff;
        h2 ^= ((b << 3) ^ h1 ^ round) & 0xff;
        h2 = (h2 * 0x85ebca6b) & 0xffffffff;
      }
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  static bool _verifyPassword(String password, UserProfile profile) {
    if (_hashPassword(password, profile.salt) == profile.passwordHash) {
      return true;
    }
    return _hashPasswordLegacy(password, profile.salt) == profile.passwordHash;
  }

  static String _encodeBase64UrlJson(Map<String, dynamic> map) {
    return base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
  }

  /// Builds a 3-part local JWT session token for a profile sign-in.
  /// (Firebase Email/Password logins still use the real server-signed RS256 JWT.)
  static String _buildProfileSessionToken(UserProfile profile, DateTime expUtc) {
    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final expSec = expUtc.millisecondsSinceEpoch ~/ 1000;
    final header = {'alg': 'HS256', 'typ': 'JWT', 'src': 'local-profile'};
    final payload = {
      'sub': 'profile_${profile.username}',
      'name': profile.displayName,
      'email': profile.email,
      'role': profile.roleName,
      'developer': profile.roleName == 'developer',
      'iat': nowSec,
      'exp': expSec,
    };
    final h = _encodeBase64UrlJson(header);
    final p = _encodeBase64UrlJson(payload);
    final sig = _hashPassword('$h.$p', profile.salt);
    return '$h.$p.${base64Url.encode(utf8.encode(sig)).replaceAll('=', '')}';
  }

  static Future<Map<String, UserProfile>> _loadMap() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_profilesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <String, UserProfile>{};
      decoded.forEach((k, v) {
        if (v is Map) {
          final p = UserProfile.fromJson(Map<String, dynamic>.from(v));
          if (p != null) {
            result[p.username] = p;
          }
        }
      });
      return result;
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveMap(Map<String, UserProfile> map) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = map.map((k, v) => MapEntry(k, v.toJson()));
    await prefs.setString(_profilesKey, jsonEncode(encoded));
  }

  static Future<UserProfile?> getProfile(String username) async {
    final key = normalizeUsername(username);
    if (key.isEmpty) return null;
    final map = await _loadMap();
    return map[key];
  }

  /// Finds a provisioned/local profile by its linked email address (case-insensitive).
  static Future<UserProfile?> getProfileByEmail(String email) async {
    final clean = email.trim().toLowerCase();
    if (clean.isEmpty || !clean.contains('@')) return null;
    final map = await _loadMap();
    for (final profile in map.values) {
      if (profile.email.trim().toLowerCase() == clean) {
        return profile;
      }
    }
    return null;
  }

  /// Verifies a password against an existing [UserProfile] and creates a local
  /// JWT session when valid.
  static Future<ProfileAuthResult> signInExistingProfile({
    required UserProfile profile,
    required String password,
  }) async {
    if (!profile.isActive) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'This account is disabled. Contact Admin.',
      );
    }
    if (!_verifyPassword(password, profile)) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Invalid email ID or password',
      );
    }

    // Automatically upgrade legacy hash format & record lastLoginAt.
    final expectedHash = _hashPassword(password, profile.salt);
    final now = DateTime.now();
    final map = await _loadMap();
    final activeProfile = profile.copyWith(
      passwordHash: expectedHash,
      lastLoginAt: now,
      updatedAt: now,
    );
    map[activeProfile.username] = activeProfile;
    await _saveMap(map);

    final expUtc = DateTime.now().toUtc().add(const Duration(days: 7));
    final token = _buildProfileSessionToken(activeProfile, expUtc);
    final session = await JwtAuthService.saveSession(
      idToken: token,
      uid: 'profile_${activeProfile.username}',
      email: activeProfile.email,
      username: activeProfile.username,
      roleName: activeProfile.roleName,
      provider: 'profile',
      expiresInSeconds: const Duration(days: 7).inSeconds,
    );
    await setActiveProfile(activeProfile.username);

    return ProfileAuthResult(
      success: true,
      profile: activeProfile,
      session: session,
      isNewProfile: false,
    );
  }

  static Future<UserProfile?> getActiveProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final activeKey = prefs.getString(_activeUsernameKey)?.trim().toLowerCase();
    final map = await _loadMap();
    if (activeKey != null && map.containsKey(activeKey)) {
      return map[activeKey];
    }
    final session = JwtAuthService.currentSession;
    if (session != null && session.username.isNotEmpty) {
      return map[session.username.toLowerCase()];
    }
    return null;
  }

  static Future<void> clearActiveProfile() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_activeUsernameKey);
  }

  static Future<void> setActiveProfile(String username) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activeUsernameKey, normalizeUsername(username));
  }

  /// Creates or updates a client/staff account from the Developer License Panel
  /// without disturbing the developer's own active login session.
  /// The client can immediately sign in with [username] + [password] and later
  /// update their password/details in My Personal Profile.
  static Future<ProfileAuthResult> provisionClientAccount({
    required String username,
    required String displayName,
    required String password,
    required String roleName,
    String email = '',
    String phone = '',
  }) async {
    final key = normalizeUsername(username);
    if (key.length < 3) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Username must be at least 3 characters.',
      );
    }
    if (password.length < 4) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Password must be at least 4 characters.',
      );
    }
    final cleanEmail = email.trim().toLowerCase();
    if (cleanEmail.isNotEmpty && !LoginIdentifierValidator.isEmail(cleanEmail)) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Enter a valid email address or leave it blank.',
      );
    }

    final map = await _loadMap();
    final salt = _generateSalt();
    final profile = UserProfile(
      username: key,
      displayName: displayName.trim().isEmpty ? username.trim() : displayName.trim(),
      roleName: roleName,
      passwordHash: _hashPassword(password, salt),
      salt: salt,
      email: cleanEmail,
      phone: phone.trim(),
      updatedAt: DateTime.now(),
    );
    map[key] = profile;
    await _saveMap(map);

    if (cleanEmail.contains('@')) {
      await JwtAuthService.registerUsernameAlias(
        username: key,
        email: cleanEmail,
      );
    }

    return ProfileAuthResult(
      success: true,
      profile: profile,
      isNewProfile: true,
    );
  }

  /// Signs in using a personal name/username + password.
  /// - If the profile already exists, verifies the password.
  /// - If it does not exist yet, creates a personal profile for the user so
  ///   they can log in immediately and update details on the Profile page.
  static Future<ProfileAuthResult> signInOrCreateProfile({
    required String name,
    required String password,
    required String roleName,
  }) async {
    final displayName = name.trim();
    final key = normalizeUsername(name);
    if (key.length < 3) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Name / Username must be at least 3 characters.',
      );
    }
    if (password.isEmpty) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Enter your password.',
      );
    }

    final map = await _loadMap();
    final existing = map[key];
    var isNew = false;
    UserProfile profile;

    if (existing != null) {
      if (!existing.isActive) {
        return const ProfileAuthResult(
          success: false,
          errorMessage: 'This account is disabled. Contact Admin.',
        );
      }
      if (!_verifyPassword(password, existing)) {
        return const ProfileAuthResult(
          success: false,
          errorMessage: 'Invalid username or password',
        );
      }
      final upgradedHash = _hashPassword(password, existing.salt);
      final now = DateTime.now();
      profile = existing.copyWith(
        roleName: roleName,
        passwordHash: upgradedHash,
        lastLoginAt: now,
        updatedAt: now,
      );
      map[key] = profile;
      await _saveMap(map);
    } else {
      isNew = true;
      final salt = _generateSalt();
      final now = DateTime.now();
      profile = UserProfile(
        username: key,
        displayName: displayName,
        roleName: roleName,
        passwordHash: _hashPassword(password, salt),
        salt: salt,
        userId: 'usr_$key',
        isActive: true,
        lastLoginAt: now,
        updatedAt: now,
      );
      map[key] = profile;
      await _saveMap(map);
    }

    final expUtc = DateTime.now().toUtc().add(const Duration(days: 7));
    final token = _buildProfileSessionToken(profile, expUtc);
    final session = await JwtAuthService.saveSession(
      idToken: token,
      uid: 'profile_${profile.username}',
      email: profile.email,
      username: profile.username,
      roleName: profile.roleName,
      provider: 'profile',
      expiresInSeconds: const Duration(days: 7).inSeconds,
    );
    await setActiveProfile(profile.username);

    return ProfileAuthResult(
      success: true,
      profile: profile,
      session: session,
      isNewProfile: isNew,
    );
  }

  /// Ensures a local profile exists after a Firebase Email/Password or social login.
  static Future<UserProfile> syncFromFirebaseSession({
    required JwtSession session,
    String displayName = '',
  }) async {
    final map = await _loadMap();
    final key = normalizeUsername(
      session.username.isNotEmpty
          ? session.username
          : (session.email.contains('@')
              ? session.email.split('@').first
              : session.uid),
    );
    final existing = map[key];
    final generatedSalt = _generateSalt();
    final profile = existing != null
        ? existing.copyWith(
            email: session.email.isNotEmpty ? session.email : existing.email,
            displayName: displayName.trim().isNotEmpty
                ? displayName.trim()
                : existing.displayName,
            roleName: session.roleName,
            updatedAt: DateTime.now(),
          )
        : UserProfile(
            username: key,
            displayName: displayName.trim().isNotEmpty
                ? displayName.trim()
                : (session.email.contains('@')
                    ? session.email.split('@').first
                    : key),
            roleName: session.roleName,
            passwordHash: _hashPassword(session.uid, generatedSalt),
            salt: generatedSalt,
            email: session.email,
            updatedAt: DateTime.now(),
          );
    map[key] = profile;
    await _saveMap(map);
    await setActiveProfile(key);
    return profile;
  }

  /// Updates the logged-in user's personal profile details and optionally password.
  static Future<ProfileAuthResult> updateProfile({
    required String originalUsername,
    required String newUsername,
    required String displayName,
    required String email,
    required String phone,
    String currentPassword = '',
    String newPassword = '',
  }) async {
    final oldKey = normalizeUsername(originalUsername);
    final newKey = normalizeUsername(newUsername);
    if (newKey.length < 3) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Username must be at least 3 characters.',
      );
    }
    if (displayName.trim().isEmpty) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Display name cannot be empty.',
      );
    }
    final cleanEmail = email.trim().toLowerCase();
    if (cleanEmail.isNotEmpty && !LoginIdentifierValidator.isEmail(cleanEmail)) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Enter a valid email address or leave it blank.',
      );
    }

    final map = await _loadMap();
    final existing = map[oldKey];
    if (existing == null) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Active profile not found.',
      );
    }
    if (newKey != oldKey && map.containsKey(newKey)) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'That username is already taken.',
      );
    }

    var passwordHash = existing.passwordHash;
    var salt = existing.salt;
    if (newPassword.isNotEmpty) {
      if (newPassword.length < 4) {
        return const ProfileAuthResult(
          success: false,
          errorMessage: 'New password must be at least 4 characters.',
        );
      }
      final currentSession = JwtAuthService.currentSession;
      final isLocalProfile = currentSession == null || currentSession.provider == 'profile';
      if (isLocalProfile && currentPassword.isEmpty) {
        return const ProfileAuthResult(
          success: false,
          errorMessage: 'Enter your current password to set a new password.',
        );
      }
      if (currentPassword.isNotEmpty) {
        if (!_verifyPassword(currentPassword, existing)) {
          return const ProfileAuthResult(
            success: false,
            errorMessage: 'Current password is incorrect.',
          );
        }
      }
      salt = _generateSalt();
      passwordHash = _hashPassword(newPassword, salt);
    }

    final updated = existing.copyWith(
      username: newKey,
      displayName: displayName.trim(),
      email: cleanEmail,
      phone: phone.trim(),
      passwordHash: passwordHash,
      salt: salt,
      updatedAt: DateTime.now(),
    );

    if (newKey != oldKey) {
      map.remove(oldKey);
    }
    map[newKey] = updated;
    await _saveMap(map);
    await setActiveProfile(newKey);

    if (cleanEmail.contains('@')) {
      await JwtAuthService.registerUsernameAlias(
        username: newKey,
        email: cleanEmail,
      );
    }

    final expUtc = DateTime.now().toUtc().add(const Duration(days: 7));
    final current = JwtAuthService.currentSession;
    final token = (current != null && current.provider != 'profile')
        ? current.idToken
        : _buildProfileSessionToken(updated, expUtc);

    final session = await JwtAuthService.saveSession(
      idToken: token,
      refreshToken: current?.refreshToken ?? '',
      uid: current?.uid ?? 'profile_${updated.username}',
      email: cleanEmail.isNotEmpty ? cleanEmail : (current?.email ?? ''),
      username: updated.username,
      roleName: updated.roleName,
      provider: current?.provider ?? 'profile',
      expiresInSeconds: const Duration(days: 7).inSeconds,
    );

    return ProfileAuthResult(
      success: true,
      profile: updated,
      session: session,
    );
  }

  /// Lists all registered user profiles sorted by username.
  static Future<List<UserProfile>> listProfiles() async {
    final map = await _loadMap();
    final list = map.values.toList()
      ..sort((a, b) => a.username.compareTo(b.username));
    return list;
  }

  /// Enables or disables a user account (Admin action).
  static Future<ProfileAuthResult> setAccountActive({
    required String username,
    required bool isActive,
  }) async {
    final key = normalizeUsername(username);
    final map = await _loadMap();
    final existing = map[key];
    if (existing == null) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Account not found.',
      );
    }
    final updated = existing.copyWith(
      isActive: isActive,
      updatedAt: DateTime.now(),
    );
    map[key] = updated;
    await _saveMap(map);
    return ProfileAuthResult(success: true, profile: updated);
  }

  /// Resets a user's password securely (Admin action).
  static Future<ProfileAuthResult> adminResetPassword({
    required String username,
    required String newPassword,
  }) async {
    if (newPassword.trim().length < 4) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Password must be at least 4 characters.',
      );
    }
    final key = normalizeUsername(username);
    final map = await _loadMap();
    final existing = map[key];
    if (existing == null) {
      return const ProfileAuthResult(
        success: false,
        errorMessage: 'Account not found.',
      );
    }
    final newSalt = _generateSalt();
    final updated = existing.copyWith(
      passwordHash: _hashPassword(newPassword, newSalt),
      salt: newSalt,
      updatedAt: DateTime.now(),
    );
    map[key] = updated;
    await _saveMap(map);
    return ProfileAuthResult(success: true, profile: updated);
  }

  /// Deletes a user account (Admin action).
  static Future<bool> deleteProfile(String username) async {
    final key = normalizeUsername(username);
    final map = await _loadMap();
    final removed = map.remove(key) != null;
    if (removed) {
      await _saveMap(map);
    }
    return removed;
  }
}
