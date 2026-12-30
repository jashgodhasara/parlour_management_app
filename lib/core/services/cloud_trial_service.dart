import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'jwt_auth_service.dart';
import 'user_profile_service.dart';

class AuthSignInResult {
  const AuthSignInResult({
    required this.success,
    this.session,
    this.errorMessage,
  });

  final bool success;
  final JwtSession? session;
  final String? errorMessage;
}

class CloudTrialStatus {
  const CloudTrialStatus({
    required this.deviceId,
    required this.status,
    required this.plan,
    required this.expiryDate,
    this.isConfigured = true,
  });

  final String deviceId;
  final String status; // 'trial' | 'paid' | 'expired' | 'blocked'
  final String plan;
  final DateTime expiryDate;
  final bool isConfigured;

  bool get isLocked {
    if (!isConfigured) return false;
    final st = status.toLowerCase();
    if (st == 'blocked') return true;
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final expDate = DateTime(expiryDate.year, expiryDate.month, expiryDate.day);
    if (st == 'expired') return true;
    if (st != 'paid' && expDate.isBefore(todayDate)) return true;
    if (st == 'paid' && expDate.isBefore(todayDate)) return true;
    return false;
  }

  int get daysRemaining {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final expDate = DateTime(expiryDate.year, expiryDate.month, expiryDate.day);
    return expDate.difference(todayDate).inDays;
  }
}

class CloudParlourRecord {
  const CloudParlourRecord({
    required this.id,
    required this.parlour,
    required this.owner,
    required this.phone,
    required this.city,
    required this.platform,
    required this.plan,
    required this.status,
    required this.monthly,
    required this.setup,
    required this.bills,
    required this.clients,
    required this.startDate,
    required this.expiryDate,
    required this.features,
    required this.notes,
    required this.lastActiveAt,
    this.adminId = 'admin01',
    this.adminPassword = '',
    this.staffId = 'user01',
    this.staffPassword = '',
  });

  final String id;
  final String parlour;
  final String owner;
  final String phone;
  final String city;
  final String platform;
  final String plan;
  final String status; // 'trial' | 'paid' | 'expired' | 'blocked'
  final int monthly;
  final int setup;
  final int bills;
  final int clients;
  final DateTime startDate;
  final DateTime expiryDate;
  final List<String> features;
  final String notes;
  final String lastActiveAt;
  final String adminId;
  final String adminPassword;
  final String staffId;
  final String staffPassword;

  int get daysRemaining {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final expDate = DateTime(expiryDate.year, expiryDate.month, expiryDate.day);
    return expDate.difference(todayDate).inDays;
  }

  bool get isExpired => daysRemaining < 0 || status.toLowerCase() == 'expired';

  Map<String, dynamic> toJson() => {
        'id': id,
        'parlour': parlour,
        'owner': owner,
        'phone': phone,
        'city': city,
        'platform': platform,
        'plan': plan,
        'status': status,
        'monthly': monthly,
        'setup': setup,
        'bills': bills,
        'clients': clients,
        'startDate': startDate.toIso8601String(),
        'expiryDate': expiryDate.toIso8601String(),
        'features': features,
        'notes': notes,
        'lastActiveAt': lastActiveAt,
        'adminId': adminId,
        'staffId': staffId,
      };
}

class CloudTrialService {
  // Paste your Firebase Project ID here (from Firebase Console -> Project Settings)
  // Or pass at build time: --dart-define=FIREBASE_PROJECT_ID=your-project-id
  static const String _defaultProjectId = String.fromEnvironment(
    'FIREBASE_PROJECT_ID',
    defaultValue: 'furni-d0a48',
  );
  static const String _defaultApiKey = String.fromEnvironment(
    'FIREBASE_API_KEY',
    defaultValue: 'AIzaSyCeWgJsGF8f-DpeuOgsSh5L41wZ1Fvbhy4',
  );

  static const _deviceIdKey = 'parlour_pro_cloud_device_id';
  static const _projectIdPrefsKey = 'parlour_pro_firebase_project_id';
  static const _cachedStatusKey = 'parlour_pro_cached_trial_status';
  static const _localParloursKey = 'parlour_pro_local_parlours_v1';
  static const _authUidKey = 'parlour_pro_fb_uid';
  static const _authIdTokenKey = 'parlour_pro_fb_id_token';
  static const _authRefreshKey = 'parlour_pro_fb_refresh_token';
  static const _authExpiryKey = 'parlour_pro_fb_expiry_ms';
  static const int defaultTrialDays = 14;

  static String? _adminIdToken;

  static String get firebaseApiKey => _defaultApiKey;

  static bool get hasAdminSession =>
      (_adminIdToken != null && _adminIdToken!.isNotEmpty) ||
      JwtAuthService.hasValidSession;

  static void setAdminToken(String? token) {
    _adminIdToken = (token != null && token.trim().isNotEmpty) ? token.trim() : null;
  }

  static void clearAdminSession() {
    _adminIdToken = null;
    JwtAuthService.clearSession();
    UserProfileService.clearActiveProfile();
  }

  static Future<void> clearAdminSessionAsync() async {
    _adminIdToken = null;
    await JwtAuthService.clearSession();
    await UserProfileService.clearActiveProfile();
  }

  /// Signs in using either a personal Name/Username or an Email ID and persists
  /// the JWT session.
  /// - Email ID (or mapped username): authenticates with Firebase Auth (real RS256 JWT).
  /// - Personal Name/Username (unmapped): authenticates with the local Personal Profile
  ///   store (creating the profile on first login so users can log in immediately and
  ///   update details on the My Personal Profile page).
  static Future<AuthSignInResult> signInWithIdentifier({
    required String identifier,
    required String password,
    required String roleName,
  }) async {
    final validationError = LoginIdentifierValidator.validate(identifier);
    if (validationError != null) {
      return AuthSignInResult(success: false, errorMessage: validationError);
    }
    if (password.isEmpty) {
      return const AuthSignInResult(
        success: false,
        errorMessage: 'Enter your password.',
      );
    }

    final cleanIdentifier = LoginIdentifierValidator.normalize(identifier);
    final isEmailInput = cleanIdentifier.contains('@');

    // 1. Check provisioned/local UserProfile first (by username OR by linked email)
    //    so clients added from the License Panel can ALWAYS log in using either
    //    their Username OR their Email ID + password.
    if (isEmailInput) {
      final emailProfile =
          await UserProfileService.getProfileByEmail(cleanIdentifier);
      if (emailProfile != null) {
        final localResult = await UserProfileService.signInExistingProfile(
          profile: emailProfile,
          password: password,
        );
        if (localResult.success && localResult.session != null) {
          _adminIdToken = null;
          return AuthSignInResult(
            success: true,
            session: localResult.session,
          );
        }
        // If local password didn't match, fall through to try Firebase Auth
        // in case this email is also a Firebase Auth account with its own password.
      }
    } else {
      final existingProfile =
          await UserProfileService.getProfile(cleanIdentifier);
      if (existingProfile != null) {
        final profileResult = await UserProfileService.signInExistingProfile(
          profile: existingProfile,
          password: password,
        );
        if (profileResult.success && profileResult.session != null) {
          _adminIdToken = null;
          return AuthSignInResult(
            success: true,
            session: profileResult.session,
          );
        }
        return const AuthSignInResult(
          success: false,
          errorMessage: 'Invalid username or password',
        );
      }
    }

    final projectId = await getProjectId();

    final resolvedEmail = isEmailInput
        ? cleanIdentifier.toLowerCase()
        : await JwtAuthService.resolveEmail(
            identifier: cleanIdentifier,
            projectId: projectId,
          );

    // Never auto-create local accounts with arbitrary roles on login.
    // Users must exist in UserProfileService or authenticate via Firebase Auth.
    if (resolvedEmail == null || !resolvedEmail.contains('@')) {
      return const AuthSignInResult(
        success: false,
        errorMessage: 'Account not found. Contact Admin or sign in with your registered email.',
      );
    }

    if (_defaultApiKey.isEmpty) {
      return const AuthSignInResult(
        success: false,
        errorMessage: 'Firebase API key is not configured.',
      );
    }

    final url = Uri.parse(
      'https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=$_defaultApiKey',
    );
    final res = await http
        .post(
          url,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'email': resolvedEmail,
            'password': password,
            'returnSecureToken': true,
          }),
        )
        .timeout(const Duration(seconds: 12));

    if (res.statusCode == 200) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final idToken = (data['idToken'] as String?) ?? '';
      final refreshToken = (data['refreshToken'] as String?) ?? '';
      final uid = (data['localId'] as String?) ?? '';
      final expiresSec = int.tryParse('${data['expiresIn'] ?? 3600}') ?? 3600;

      if (!JwtTokenUtils.isValidStructure(idToken)) {
        return const AuthSignInResult(
          success: false,
          errorMessage: 'Server returned an invalid authentication token.',
        );
      }

      // Derive a default username alias from email prefix on email login,
      // or keep the exact username the user typed.
      final usernameAlias = isEmailInput
          ? resolvedEmail.split('@').first.toLowerCase()
          : cleanIdentifier.toLowerCase();

      // Detect role from Firebase JWT claims when present.
      final parsedJwt = JwtTokenUtils.parse(idToken);
      final resolvedRoleName = (parsedJwt?.isDeveloper == true)
          ? 'developer'
          : (parsedJwt?.role.toLowerCase() == 'staff')
              ? 'staff'
              : (parsedJwt?.role.toLowerCase() == 'admin' ||
                      parsedJwt?.role.toLowerCase() == 'owner')
                  ? 'owner'
                  : roleName;

      final session = await JwtAuthService.saveSession(
        idToken: idToken,
        refreshToken: refreshToken,
        uid: uid,
        email: resolvedEmail,
        username: usernameAlias,
        roleName: resolvedRoleName,
        provider: 'password',
        expiresInSeconds: expiresSec,
      );
      await UserProfileService.syncFromFirebaseSession(session: session);
      _adminIdToken = session.idToken;
      return AuthSignInResult(success: true, session: session);
    }

    return AuthSignInResult(
      success: false,
      errorMessage: _friendlyFirebaseAuthError(res.body, isEmailInput),
    );
  }

  static String _friendlyFirebaseAuthError(String body, bool isEmailInput) {
    try {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final message = (decoded['error']?['message'] as String?) ?? '';
      switch (message) {
        case 'INVALID_LOGIN_CREDENTIALS':
        case 'INVALID_PASSWORD':
        case 'EMAIL_NOT_FOUND':
          return isEmailInput
              ? 'Invalid email ID or password'
              : 'Invalid username or password';
        case 'USER_DISABLED':
          return 'This account has been disabled';
        case 'TOO_MANY_ATTEMPTS_TRY_LATER':
          return 'Too many attempts. Please try again later';
        case 'INVALID_EMAIL':
          return 'Invalid email address format';
        default:
          return isEmailInput
              ? 'Invalid email ID or password'
              : 'Invalid username or password';
      }
    } catch (_) {
      return isEmailInput
          ? 'Invalid email ID or password'
          : 'Invalid username or password';
    }
  }

  /// Signs in Developer/Admin using Firebase Email/Password Auth REST API.
  /// Throws a readable error if credentials are wrong or Email/Password Auth is disabled.
  static Future<bool> signInAdminWithEmail({
    required String email,
    required String password,
    String roleName = 'owner',
  }) async {
    final result = await signInWithIdentifier(
      identifier: email,
      password: password,
      roleName: roleName,
    );
    return result.success;
  }

  /// Restores a previously saved JWT session if valid or refreshable.
  static Future<JwtSession?> restoreJwtSession() async {
    final session = await JwtAuthService.restoreSession(
      firebaseApiKey: _defaultApiKey,
    );
    _adminIdToken = (session != null && session.provider != 'profile')
        ? session.idToken
        : null;
    return session;
  }

  /// Returns a valid Firebase Auth (uid, idToken) for this client device using
  /// Anonymous Auth REST API, refreshing when expired. Returns null if disabled/offline.
  static Future<({String uid, String idToken})?> _ensureClientAuth() async {
    if (_defaultApiKey.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final uid = prefs.getString(_authUidKey) ?? '';
      final idToken = prefs.getString(_authIdTokenKey) ?? '';
      final refreshToken = prefs.getString(_authRefreshKey) ?? '';
      final expiryMs = prefs.getInt(_authExpiryKey) ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      if (uid.isNotEmpty && idToken.isNotEmpty && nowMs < expiryMs - 60000) {
        return (uid: uid, idToken: idToken);
      }

      if (refreshToken.isNotEmpty) {
        final refUrl = Uri.parse(
          'https://securetoken.googleapis.com/v1/token?key=$_defaultApiKey',
        );
        final refRes = await http
            .post(
              refUrl,
              headers: {'Content-Type': 'application/x-www-form-urlencoded'},
              body: 'grant_type=refresh_token&refresh_token=$refreshToken',
            )
            .timeout(const Duration(seconds: 10));
        if (refRes.statusCode == 200) {
          final d = jsonDecode(refRes.body) as Map<String, dynamic>;
          final newToken = (d['id_token'] as String?) ?? '';
          final newRefresh = (d['refresh_token'] as String?) ?? refreshToken;
          final newUid = (d['user_id'] as String?) ?? uid;
          final expiresSec = int.tryParse('${d['expires_in'] ?? 3600}') ?? 3600;
          if (newToken.isNotEmpty && newUid.isNotEmpty) {
            await prefs.setString(_authUidKey, newUid);
            await prefs.setString(_authIdTokenKey, newToken);
            await prefs.setString(_authRefreshKey, newRefresh);
            await prefs.setInt(_authExpiryKey, nowMs + expiresSec * 1000);
            return (uid: newUid, idToken: newToken);
          }
        }
      }

      // First-time anonymous sign-in
      final signUpUrl = Uri.parse(
        'https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=$_defaultApiKey',
      );
      final res = await http
          .post(
            signUpUrl,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'returnSecureToken': true}),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        final newToken = (d['idToken'] as String?) ?? '';
        final newRefresh = (d['refreshToken'] as String?) ?? '';
        final newUid = (d['localId'] as String?) ?? '';
        final expiresSec = int.tryParse('${d['expiresIn'] ?? 3600}') ?? 3600;
        if (newToken.isNotEmpty && newUid.isNotEmpty) {
          await prefs.setString(_authUidKey, newUid);
          await prefs.setString(_authIdTokenKey, newToken);
          await prefs.setString(_authRefreshKey, newRefresh);
          await prefs.setInt(_authExpiryKey, nowMs + expiresSec * 1000);
          return (uid: newUid, idToken: newToken);
        }
      }
    } catch (_) {
      // Gracefully fall back if Anonymous Auth is not yet enabled in Console
    }
    return null;
  }

  static Future<Map<String, String>> _authHeaders({
    bool json = false,
    bool preferAdmin = false,
  }) async {
    final headers = <String, String>{};
    if (json) headers['Content-Type'] = 'application/json';
    if (preferAdmin) {
      try {
        final fbUser = FirebaseAuth.instance.currentUser;
        if (fbUser != null && !fbUser.isAnonymous) {
          final token = await fbUser.getIdToken();
          if (token != null && token.isNotEmpty) {
            headers['Authorization'] = 'Bearer $token';
            return headers;
          }
        }
      } catch (_) {}
      final session = JwtAuthService.currentSession;
      final isFirebaseSession =
          session != null && session.isValid && session.provider != 'profile';
      if (isFirebaseSession) {
        if (session.isExpired() && session.refreshToken.isNotEmpty) {
          final refreshed = await JwtAuthService.refreshSession(
            session: session,
            firebaseApiKey: _defaultApiKey,
          );
          if (refreshed != null) {
            _adminIdToken = refreshed.idToken;
            headers['Authorization'] = refreshed.authorizationHeader;
            return headers;
          }
        } else if (!session.isExpired()) {
          headers['Authorization'] = session.authorizationHeader;
          return headers;
        }
      }
      if (_adminIdToken != null &&
          _adminIdToken!.isNotEmpty &&
          session?.provider != 'profile') {
        headers['Authorization'] = 'Bearer $_adminIdToken';
        return headers;
      }
    }
    final client = await _ensureClientAuth();
    if (client != null) {
      headers['Authorization'] = 'Bearer ${client.idToken}';
    }
    return headers;
  }

  static Future<String> getProjectId() async {
    if (_defaultProjectId.trim().isNotEmpty) {
      return _defaultProjectId.trim();
    }
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_projectIdPrefsKey) ?? '').trim();
  }

  static Future<void> setProjectId(String projectId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_projectIdPrefsKey, projectId.trim());
  }

  static Future<String> getOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_deviceIdKey);
    if (id != null && id.trim().isNotEmpty) return id;
    final prefix = kIsWeb ? 'web' : 'and';
    id = '${prefix}_${DateTime.now().millisecondsSinceEpoch}';
    await prefs.setString(_deviceIdKey, id);
    return id;
  }

  static String _isoDate(DateTime d) {
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  static Map<String, dynamic> _strVal(String v) => {'stringValue': v};
  static Map<String, dynamic> _intVal(int v) => {'integerValue': v.toString()};
  static Map<String, dynamic> _arrayStrVal(List<String> list) => {
        'arrayValue': {
          'values': list.map((e) => {'stringValue': e}).toList(),
        }
      };

  static String _readStr(Map<String, dynamic>? fields, String key, String fallback) {
    final f = fields?[key];
    if (f is Map && f['stringValue'] is String) {
      return f['stringValue'] as String;
    }
    return fallback;
  }

  static int _readInt(Map<String, dynamic>? fields, String key, int fallback) {
    final f = fields?[key];
    if (f is Map) {
      final iv = f['integerValue'];
      if (iv is String) return int.tryParse(iv) ?? fallback;
      if (iv is num) return iv.toInt();
      final dv = f['doubleValue'];
      if (dv is num) return dv.toInt();
    }
    return fallback;
  }

  static List<String> _readStrList(Map<String, dynamic>? fields, String key) {
    final f = fields?[key];
    if (f is Map) {
      final av = f['arrayValue'];
      if (av is Map && av['values'] is List) {
        final values = av['values'] as List;
        return values
            .whereType<Map>()
            .map((m) => m['stringValue'])
            .whereType<String>()
            .toList();
      }
    }
    return const [];
  }

  static Future<List<CloudParlourRecord>> loadLocalParlours() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_localParloursKey);
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return list.whereType<Map>().map((m) {
        final j = Map<String, dynamic>.from(m);
        return CloudParlourRecord(
          id: (j['id'] as String?) ?? '',
          parlour: (j['parlour'] as String?) ?? 'Unnamed Parlour',
          owner: (j['owner'] as String?) ?? '',
          phone: (j['phone'] as String?) ?? '',
          city: (j['city'] as String?) ?? '',
          platform: (j['platform'] as String?) ?? 'Web',
          plan: (j['plan'] as String?) ?? 'Trial',
          status: (j['status'] as String?) ?? 'trial',
          monthly: (j['monthly'] as num?)?.toInt() ?? 499,
          setup: (j['setup'] as num?)?.toInt() ?? 0,
          bills: (j['bills'] as num?)?.toInt() ?? 0,
          clients: (j['clients'] as num?)?.toInt() ?? 0,
          startDate: DateTime.tryParse((j['startDate'] as String?) ?? '') ??
              DateTime.now(),
          expiryDate: DateTime.tryParse((j['expiryDate'] as String?) ?? '') ??
              DateTime.now().add(const Duration(days: defaultTrialDays)),
          features: (j['features'] is List)
              ? (j['features'] as List).map((e) => e.toString()).toList()
              : const [],
          notes: (j['notes'] as String?) ?? '',
          lastActiveAt: (j['lastActiveAt'] as String?) ?? '',
          adminId: (j['adminId'] as String?) ?? 'admin01',
          adminPassword: '',
          staffId: (j['staffId'] as String?) ?? 'user01',
          staffPassword: '',
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveLocalParlour(CloudParlourRecord record) async {
    final existing = (await loadLocalParlours()).toList();
    final idx = existing.indexWhere((r) => r.id == record.id);
    if (idx >= 0) {
      existing[idx] = record;
    } else {
      existing.add(record);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _localParloursKey,
      jsonEncode(existing.map((r) => r.toJson()).toList()),
    );
  }

  static Future<void> saveAllLocalParlours(List<CloudParlourRecord> records) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _localParloursKey,
      jsonEncode(records.map((r) => r.toJson()).toList()),
    );
  }

  static Future<List<CloudParlourRecord>> fetchAllParlours() async {
    final projectId = await getProjectId();
    final localList = await loadLocalParlours();
    if (projectId.isEmpty) return localList;

    final url = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/parlours?pageSize=200',
    );
    final res = await http
        .get(url, headers: await _authHeaders(preferAdmin: true))
        .timeout(const Duration(seconds: 12));
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw Exception(
        'Cloud sync requires a Firebase Developer account (HTTP ${res.statusCode}).',
      );
    }
    if (res.statusCode != 200) {
      throw Exception('Failed to load parlours (HTTP ${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final docs = (data['documents'] as List?) ?? const [];
    final records = <CloudParlourRecord>[];

    for (final raw in docs) {
      if (raw is! Map<String, dynamic>) continue;
      final fields = raw['fields'] as Map<String, dynamic>?;
      final docName = (raw['name'] as String?) ?? '';
      final docId = docName.split('/').isNotEmpty ? docName.split('/').last : '';
      final id = _readStr(fields, 'id', docId);
      final startStr = _readStr(fields, 'start', _isoDate(DateTime.now()));
      final expiryStr = _readStr(
        fields,
        'expiry',
        _isoDate(DateTime.now().add(const Duration(days: defaultTrialDays))),
      );
      records.add(
        CloudParlourRecord(
          id: id.isEmpty ? docId : id,
          parlour: _readStr(fields, 'parlour', 'Unnamed Parlour'),
          owner: _readStr(fields, 'owner', ''),
          phone: _readStr(fields, 'phone', ''),
          city: _readStr(fields, 'city', ''),
          platform: _readStr(fields, 'platform', 'Android'),
          plan: _readStr(fields, 'plan', 'Trial'),
          status: _readStr(fields, 'status', 'trial'),
          monthly: _readInt(fields, 'monthly', 499),
          setup: _readInt(fields, 'setup', 0),
          bills: _readInt(fields, 'bills', 0),
          clients: _readInt(fields, 'clients', 0),
          startDate: DateTime.tryParse(startStr) ?? DateTime.now(),
          expiryDate: DateTime.tryParse(expiryStr) ??
              DateTime.now().add(const Duration(days: defaultTrialDays)),
          features: _readStrList(fields, 'features'),
          notes: _readStr(fields, 'notes', ''),
          lastActiveAt: _readStr(fields, 'lastActiveAt', ''),
          adminId: _readStr(fields, 'adminId', 'admin01'),
          adminPassword: '',
          staffId: _readStr(fields, 'staffId', 'user01'),
          staffPassword: '',
        ),
      );
    }

    records.sort((a, b) => b.lastActiveAt.compareTo(a.lastActiveAt));
    await saveAllLocalParlours(records);
    return records;
  }

  static Future<void> updateParlourAccess({
    required String deviceId,
    required String status,
    required String plan,
    required DateTime startDate,
    required DateTime expiryDate,
    required int monthly,
    required int setup,
    required String notes,
  }) async {
    final projectId = await getProjectId();
    if (projectId.isEmpty) {
      throw Exception('Firebase Project ID is not configured.');
    }
    final baseUrl =
        'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/parlours/$deviceId';
    final patchUrl = Uri.parse(
      '$baseUrl?updateMask.fieldPaths=status&updateMask.fieldPaths=plan'
      '&updateMask.fieldPaths=start&updateMask.fieldPaths=expiry'
      '&updateMask.fieldPaths=monthly&updateMask.fieldPaths=setup'
      '&updateMask.fieldPaths=notes',
    );
    final body = {
      'fields': {
        'status': _strVal(status),
        'plan': _strVal(plan),
        'start': _strVal(_isoDate(startDate)),
        'expiry': _strVal(_isoDate(expiryDate)),
        'monthly': _intVal(monthly),
        'setup': _intVal(setup),
        'notes': _strVal(notes),
      },
    };
    final res = await http
        .patch(
          patchUrl,
          headers: await _authHeaders(json: true, preferAdmin: true),
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to update client (HTTP ${res.statusCode})');
    }
  }

  static Future<void> updateParlourCredentials({
    required String deviceId,
    required String adminId,
    required String adminPassword,
  }) async {
    final projectId = await getProjectId();
    if (projectId.isEmpty) {
      throw Exception('Firebase Project ID is not configured.');
    }
    final baseUrl =
        'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/parlours/$deviceId';
    final patchUrl = Uri.parse(
      '$baseUrl?updateMask.fieldPaths=adminId',
    );
    final body = {
      'fields': {
        'adminId': _strVal(adminId.trim().isEmpty ? 'admin01' : adminId.trim()),
      },
    };
    final res = await http
        .patch(
          patchUrl,
          headers: await _authHeaders(json: true, preferAdmin: true),
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to reset password (HTTP ${res.statusCode})');
    }
  }

  /// Creates a new parlour client directly from Developer Panel with custom IDs,
  /// passwords, and custom From->To demo/plan dates.
  static Future<String> createParlourClient({
    required String parlourName,
    required String ownerName,
    required String phone,
    required String city,
    required String adminId,
    required String adminPassword,
    required String staffId,
    required String staffPassword,
    required String status,
    required String plan,
    required DateTime startDate,
    required DateTime expiryDate,
    required int monthly,
    required int setup,
    required String notes,
  }) async {
    final projectId = await getProjectId();
    if (projectId.isEmpty) {
      throw Exception('Firebase Project ID is not configured.');
    }
    final cleanSlug = parlourName
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final docId =
        '${cleanSlug.isEmpty ? "parlour" : cleanSlug}_${DateTime.now().millisecondsSinceEpoch}';
    final url = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/parlours/$docId',
    );
    final body = {
      'fields': {
        'id': _strVal(docId),
        'parlour': _strVal(parlourName.trim()),
        'owner': _strVal(ownerName.trim()),
        'phone': _strVal(phone.trim()),
        'city': _strVal(city.trim()),
        'platform': _strVal('Web'),
        'plan': _strVal(plan.trim().isEmpty ? 'Trial' : plan.trim()),
        'status': _strVal(status),
        'monthly': _intVal(monthly),
        'setup': _intVal(setup),
        'bills': _intVal(0),
        'clients': _intVal(0),
        'start': _strVal(_isoDate(startDate)),
        'expiry': _strVal(_isoDate(expiryDate)),
        'features': _arrayStrVal(const []),
        'notes': _strVal(notes.trim()),
        'lastActiveAt': _strVal(DateTime.now().toIso8601String()),
        'adminId': _strVal(adminId.trim().isEmpty ? 'admin01' : adminId.trim()),
        'staffId': _strVal(staffId.trim().isEmpty ? 'user01' : staffId.trim()),
      },
    };
    final res = await http
        .patch(
          url,
          headers: await _authHeaders(json: true, preferAdmin: true),
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to create client (HTTP ${res.statusCode})');
    }
    return docId;
  }

  /// Permanently deletes a parlour client/demo document from Firestore.
  static Future<void> deleteParlourClient(String deviceId) async {
    final projectId = await getProjectId();
    if (projectId.isEmpty) {
      throw Exception('Firebase Project ID is not configured.');
    }
    final url = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/parlours/$deviceId',
    );
    final res = await http
        .delete(url, headers: await _authHeaders(preferAdmin: true))
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200 && res.statusCode != 204 && res.statusCode != 404) {
      throw Exception('Failed to delete demo (HTTP ${res.statusCode})');
    }
  }

  /// Resolves the best active Firebase Auth credentials:
  /// 1) Signed-in FirebaseAuth user (Google / Facebook / Email)
  /// 2) Stored Firebase JWT session
  /// 3) Anonymous device auth fallback
  static Future<({String uid, String idToken, bool isSignedInUser})?>
      _resolveActiveAuth() async {
    try {
      final fbUser = FirebaseAuth.instance.currentUser;
      if (fbUser != null) {
        final token = await fbUser.getIdToken();
        if (token != null && token.isNotEmpty) {
          return (
            uid: fbUser.uid,
            idToken: token,
            isSignedInUser: !fbUser.isAnonymous,
          );
        }
      }
    } catch (_) {
      // Fall back to REST session/anonymous auth when FirebaseAuth is not ready.
    }

    final session = JwtAuthService.currentSession;
    if (session != null && session.isValid && session.provider != 'profile') {
      if (session.isExpired() && session.refreshToken.isNotEmpty) {
        final refreshed = await JwtAuthService.refreshSession(
          session: session,
          firebaseApiKey: _defaultApiKey,
        );
        if (refreshed != null) {
          return (
            uid: refreshed.uid,
            idToken: refreshed.idToken,
            isSignedInUser: true,
          );
        }
      } else if (!session.isExpired() && session.idToken.isNotEmpty) {
        return (
          uid: session.uid,
          idToken: session.idToken,
          isSignedInUser: true,
        );
      }
    }

    final anon = await _ensureClientAuth();
    if (anon != null) {
      return (uid: anon.uid, idToken: anon.idToken, isSignedInUser: false);
    }
    return null;
  }

  /// Returns a shared sync document ID (`uid_<uid>`) when signed in with a real
  /// account so Desktop & Mobile automatically share the exact same data, or
  /// falls back to the local device ID.
  static Future<String> getSyncDocumentId() async {
    final auth = await _resolveActiveAuth();
    if (auth != null && auth.isSignedInUser && auth.uid.isNotEmpty) {
      return 'uid_${auth.uid}';
    }
    return getOrCreateDeviceId();
  }

  /// Returns whether cross-device account sync is active (vs device-only).
  static Future<({bool isAccountLinked, String? email, String syncId})>
      getSyncIdentityInfo() async {
    final auth = await _resolveActiveAuth();
    String? email;
    try {
      email = FirebaseAuth.instance.currentUser?.email;
    } catch (_) {}
    email ??= JwtAuthService.currentSession?.email;
    final linked = auth != null && auth.isSignedInUser && auth.uid.isNotEmpty;
    final syncId = linked ? 'uid_${auth.uid}' : await getOrCreateDeviceId();
    return (isAccountLinked: linked, email: email, syncId: syncId);
  }

  /// Uploads a full serialized JSON backup to Firestore `backups/{syncId}`.
  static Future<DateTime> uploadCloudBackup({
    required String payloadJson,
    String? customDeviceId,
  }) async {
    final projectId = await getProjectId();
    if (projectId.isEmpty) {
      throw Exception('Firebase Project ID is not configured.');
    }
    if (payloadJson.length > 880000) {
      throw Exception(
        'Backup is too large for single cloud document (>880 KB). Use JSON file backup instead.',
      );
    }
    final syncDocId =
        (customDeviceId != null && customDeviceId.trim().isNotEmpty)
            ? customDeviceId.trim()
            : await getSyncDocumentId();
    final now = DateTime.now();
    final url = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/backups/$syncDocId',
    );
    final auth = await _resolveActiveAuth();
    if (auth == null) {
      throw Exception('Cloud sync requires authentication.');
    }
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ${auth.idToken}',
    };
    final fields = <String, dynamic>{
      'deviceId': _strVal(syncDocId),
      'payloadJson': _strVal(payloadJson),
      'backedUpAt': _strVal(now.toIso8601String()),
      'ownerUid': _strVal(auth.uid),
    };
    final body = {'fields': fields};
    final res = await http
        .patch(
          url,
          headers: headers,
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('Cloud backup failed (HTTP ${res.statusCode})');
    }
    return now;
  }

  /// Fetches the saved JSON backup and its timestamp from Firestore.
  static Future<({String payloadJson, DateTime? backedUpAt})>
      fetchCloudBackupWithMeta({String? customDeviceId}) async {
    final projectId = await getProjectId();
    if (projectId.isEmpty) {
      throw Exception('Firebase Project ID is not configured.');
    }
    final syncDocId =
        (customDeviceId != null && customDeviceId.trim().isNotEmpty)
            ? customDeviceId.trim()
            : await getSyncDocumentId();
    final url = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/backups/$syncDocId',
    );
    final auth = await _resolveActiveAuth();
    final headers = <String, String>{};
    if (auth != null) {
      headers['Authorization'] = 'Bearer ${auth.idToken}';
    }
    final res = await http
        .get(url, headers: headers)
        .timeout(const Duration(seconds: 20));
    if (res.statusCode == 404) {
      throw Exception('No cloud backup found for Sync ID: $syncDocId');
    }
    if (res.statusCode != 200) {
      throw Exception('Cloud restore failed (HTTP ${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final fields = data['fields'] as Map<String, dynamic>?;
    final jsonStr = _readStr(fields, 'payloadJson', '');
    if (jsonStr.trim().isEmpty) {
      throw Exception('Cloud backup document is empty.');
    }
    final backedUpAt = DateTime.tryParse(_readStr(fields, 'backedUpAt', ''));
    return (payloadJson: jsonStr, backedUpAt: backedUpAt);
  }

  /// Fetches the saved JSON backup for the given Device/Sync ID from Firestore.
  static Future<String> fetchCloudBackup({String? customDeviceId}) async {
    final res = await fetchCloudBackupWithMeta(customDeviceId: customDeviceId);
    return res.payloadJson;
  }

  /// Syncs parlour usage stats to Firebase Firestore REST API and returns
  /// the admin-controlled trial/subscription status.
  static Future<CloudTrialStatus> syncAndFetchStatus({
    required String parlourName,
    required String ownerName,
    required String phone,
    required String city,
    required int billsCount,
    required int clientsCount,
    required List<String> featuresUsed,
  }) async {
    final deviceId = await getOrCreateDeviceId();
    final projectId = await getProjectId();

    if (projectId.isEmpty) {
      return CloudTrialStatus(
        deviceId: deviceId,
        status: 'trial',
        plan: 'Local',
        expiryDate: DateTime.now().add(const Duration(days: defaultTrialDays)),
        isConfigured: false,
      );
    }

    final url = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/parlours/$deviceId',
    );
    final platform = kIsWeb ? 'Web' : 'Android';
    final nowIso = DateTime.now().toIso8601String();

    try {
      final clientAuth = await _ensureClientAuth();
      final getHeaders = await _authHeaders();
      // 1. Check if document already exists
      final getRes = await http
          .get(url, headers: getHeaders)
          .timeout(const Duration(seconds: 8));

      if (getRes.statusCode == 200) {
        final data = jsonDecode(getRes.body) as Map<String, dynamic>;
        final fields = data['fields'] as Map<String, dynamic>?;

        // Update only usage fields (do NOT overwrite admin-controlled status/expiry/plan)
        final patchUrl = Uri.parse(
          '$url?updateMask.fieldPaths=parlour&updateMask.fieldPaths=owner'
          '&updateMask.fieldPaths=phone&updateMask.fieldPaths=city'
          '&updateMask.fieldPaths=platform&updateMask.fieldPaths=bills'
          '&updateMask.fieldPaths=clients&updateMask.fieldPaths=features'
          '&updateMask.fieldPaths=lastActiveAt',
        );
        final patchBody = {
          'fields': {
            'parlour': _strVal(parlourName),
            'owner': _strVal(ownerName),
            'phone': _strVal(phone),
            'city': _strVal(city),
            'platform': _strVal(platform),
            'bills': _intVal(billsCount),
            'clients': _intVal(clientsCount),
            'features': _arrayStrVal(featuresUsed),
            'lastActiveAt': _strVal(nowIso),
          }
        };
        await http
            .patch(
              patchUrl,
              headers: await _authHeaders(json: true),
              body: jsonEncode(patchBody),
            )
            .timeout(const Duration(seconds: 8));

        final statusStr = _readStr(fields, 'status', 'trial');
        final planStr = _readStr(fields, 'plan', 'Trial');
        final expiryStr = _readStr(
          fields,
          'expiry',
          _isoDate(DateTime.now().add(const Duration(days: defaultTrialDays))),
        );
        final expiryDate =
            DateTime.tryParse(expiryStr) ?? DateTime.now().add(const Duration(days: defaultTrialDays));

        final result = CloudTrialStatus(
          deviceId: deviceId,
          status: statusStr,
          plan: planStr,
          expiryDate: expiryDate,
        );
        await _cacheStatus(result);
        return result;
      } else if (getRes.statusCode == 404) {
        // 2. First time: auto-create trial document in Firestore
        final start = DateTime.now();
        final expiry = start.add(const Duration(days: defaultTrialDays));
        final createFields = <String, dynamic>{
          'id': _strVal(deviceId),
          'parlour': _strVal(parlourName),
          'owner': _strVal(ownerName),
          'phone': _strVal(phone),
          'city': _strVal(city),
          'platform': _strVal(platform),
          'plan': _strVal('Trial'),
          'status': _strVal('trial'),
          'monthly': _intVal(499),
          'setup': _intVal(0),
          'bills': _intVal(billsCount),
          'clients': _intVal(clientsCount),
          'start': _strVal(_isoDate(start)),
          'expiry': _strVal(_isoDate(expiry)),
          'features': _arrayStrVal(featuresUsed),
          'notes': _strVal('Auto-registered from $platform app'),
          'lastActiveAt': _strVal(nowIso),
        };
        if (clientAuth != null) {
          createFields['ownerUid'] = _strVal(clientAuth.uid);
        }
        final createBody = {'fields': createFields};
        await http
            .patch(
              url,
              headers: await _authHeaders(json: true),
              body: jsonEncode(createBody),
            )
            .timeout(const Duration(seconds: 8));

        final result = CloudTrialStatus(
          deviceId: deviceId,
          status: 'trial',
          plan: 'Trial',
          expiryDate: expiry,
        );
        await _cacheStatus(result);
        return result;
      }
    } catch (_) {
      // Offline fallback: return cached status if available
      final cached = await _loadCachedStatus(deviceId);
      if (cached != null) return cached;
    }

    return CloudTrialStatus(
      deviceId: deviceId,
      status: 'trial',
      plan: 'Trial',
      expiryDate: DateTime.now().add(const Duration(days: defaultTrialDays)),
      isConfigured: false,
    );
  }

  static Future<void> _cacheStatus(CloudTrialStatus s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _cachedStatusKey,
      jsonEncode({
        'status': s.status,
        'plan': s.plan,
        'expiry': s.expiryDate.toIso8601String(),
      }),
    );
  }

  static Future<CloudTrialStatus?> _loadCachedStatus(String deviceId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cachedStatusKey);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return CloudTrialStatus(
        deviceId: deviceId,
        status: (map['status'] as String?) ?? 'trial',
        plan: (map['plan'] as String?) ?? 'Trial',
        expiryDate: DateTime.tryParse((map['expiry'] as String?) ?? '') ??
            DateTime.now().add(const Duration(days: defaultTrialDays)),
      );
    } catch (_) {
      return null;
    }
  }
}
